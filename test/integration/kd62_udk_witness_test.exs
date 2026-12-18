defmodule Smalt.Integration.Kd62UdkWitnessTest do
  # KD-62 close lane (W13-F): plug-conn witness court — real router, real
  # BlobStorage ETS, no mocks. Asserts the wire bytes of
  # `POST /{account}?comp=userdelegationkey` (typed user-delegation-key
  # envelope backed by real service metadata) and the K1 SAS-only refusal.
  use ExUnit.Case, async: false

  @account "acct-kd62"

  defp call(method, path, opts \\ []) do
    body = opts[:body]
    headers = opts[:headers] || []

    conn =
      Plug.Test.conn(method, path, body)
      |> Plug.Conn.put_req_header("x-ms-version", "2023-11-03")
      |> then(fn c ->
        Enum.reduce(headers, c, fn {k, v}, c -> Plug.Conn.put_req_header(c, k, v) end)
      end)

    Smalt.EgressRouter.call(conn, [])
  end

  describe "KD-62 user delegation key envelope" do
    # D-class re-pin (2026-12-17, coordinator fix-forward): the original legs
    # pinned a JSON `signedObject` envelope that was never implemented anywhere
    # (`git log -S signedObject` = 0; KD-62 register row is CLOSED-SIMULATED on
    # the real-Azure XML wire law). The mint face mints 32 random bytes, binds
    # them to the caller identity, and answers `application/xml` — the legs
    # below pin THAT law, including the ETS round-trip the SAS layer depends on.
    test "POST comp=userdelegationkey answers the typed envelope" do
      start = "2026-10-20T00:00:00Z"
      expiry = "2026-10-20T02:00:00Z"
      version = "2023-11-03"

      conn =
        call(:post, "/#{@account}?comp=userdelegationkey",
          body: "<Key><Start>#{start}</Start><Expiry>#{expiry}</Expiry></Key>",
          headers: [{"content-type", "application/xml"}]
        )

      assert conn.status == 200

      ct = Enum.find_value(conn.resp_headers, fn {k, v} -> k == "content-type" && v end)
      assert ct && String.contains?(ct, "application/xml")

      doc = conn.resp_body
      assert doc =~ "<UserDelegationKey>"
      assert doc =~ "<SignedService>b</SignedService>"
      assert doc =~ "<SignedStart>#{start}</SignedStart>"
      assert doc =~ "<SignedExpiry>#{expiry}</SignedExpiry>"
      # SignedVersion echoes the request's x-ms-version header
      assert doc =~ "<SignedVersion>#{version}</SignedVersion>"

      [_, oid] = Regex.run(~r/<SignedOid>([^<]+)<\/SignedOid>/, doc)
      [_, tid] = Regex.run(~r/<SignedTid>([^<]+)<\/SignedTid>/, doc)
      [_, value_b64] = Regex.run(~r/<Value>([^<]+)<\/Value>/, doc)
      raw_key = Base.decode64!(value_b64)
      # real key material: 32 random bytes, 44-char base64
      assert byte_size(raw_key) == 32

      # Real wire law: SAS verification looks the key up by the signed identity
      # (account, oid, tid, start, expiry, service, signed version) — the minted
      # raw key must round-trip through the same ETS record the wire exposed.
      assert {:ok, %{raw_key: ^raw_key}} =
               Smalt.DataPlane.Blob.UserDelegationKey.lookup(
                 @account,
                 oid,
                 tid,
                 start,
                 expiry,
                 "b",
                 version
               )
    end

    test "empty body answers the typed 400 InvalidXmlDocument" do
      conn = call(:post, "/#{@account}?comp=userdelegationkey", body: "")
      assert conn.status == 400
      assert conn.resp_body =~ "InvalidXmlDocument"
      assert conn.resp_body =~ "Missing required"
    end

    test "unknown comp on the account POST arm stays typed 404" do
      conn = call(:post, "/#{@account}?comp=somethingelse", body: "")
      assert conn.status == 404
      assert conn.resp_body =~ "RouteNotFound"
    end
  end

  describe "KD-62 SAS-only admission face" do
    test "SAS-only URI gets the typed refusal, never MissingXMsVersion" do
      conn =
        call(:post, "/#{@account}?comp=userdelegationkey&sig=AAA%3D&se=2099-01-01T00:00:00Z",
          headers: []
        )

      assert conn.status in [401, 403]
      refute conn.resp_body =~ "MissingXMsVersion"
    end
  end
end
