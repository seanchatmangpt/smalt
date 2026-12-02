defmodule Smalt.AWS.W304SigV4Test do
  use ExUnit.Case, async: true
  import Plug.Test
  import Plug.Conn
  alias Smalt.AWS.{S3, SigV4}
  alias Smalt.AWS.S3.Router

  doctest Smalt.AWS.SigV4

  @creds %{"AKIDTEST" => "secretTEST"}
  @date "20260101T000000Z"
  @now 1_767_225_600

  defp amz(unix), do: unix |> DateTime.from_unix!() |> Calendar.strftime("%Y%m%dT%H%M%SZ")

  defp signed(opts \\ []) do
    date = Keyword.get(opts, :date, @date)
    body = Keyword.get(opts, :body, "hi")
    sign_hdrs = Keyword.get(opts, :sign_hdrs, [{"host", "localhost"}, {"x-amz-date", date}])
    extra = Keyword.get(opts, :extra, [])
    hs = sign_hdrs ++ extra

    auth =
      SigV4.sign(%{method: "PUT", path: "/b/k", query: "", headers: hs, body: body,
                   payload_hash: Keyword.get(opts, :payload_hash),
                   access_key_id: "AKIDTEST", secret: "secretTEST", region: "us-east-1",
                   service: "s3", amz_date: Keyword.get(opts, :scope_date, date)})

    Enum.reduce(hs, conn("PUT", "/b/k", body), fn {k, v}, c -> %{c | req_headers: c.req_headers ++ [{k, v}]} end)
    |> put_req_header("authorization", auth)
  end

  test "fresh date verifies; stale and future dates are refused" do
    # config/test.exs sets :sigv4_max_skew to :infinity; pin the production skew explicitly.
    s = [max_skew: 900]
    assert {:ok, "AKIDTEST"} = SigV4.verify(signed(), "hi", @creds, [now: @now + 60] ++ s)
    assert {:error, :mismatch} = SigV4.verify(signed(), "hi", @creds, [now: @now + 901] ++ s)
    assert {:error, :mismatch} = SigV4.verify(signed(), "hi", @creds, [now: @now - 901] ++ s)
    assert {:ok, _} = SigV4.verify(signed(), "hi", @creds, [now: @now + 900] ++ s)
  end

  test "default clock rejects a long-past date when skew is explicit" do
    assert {:error, :mismatch} = SigV4.verify(signed(), "hi", @creds, max_skew: 900)
    fresh = amz(System.system_time(:second))
    assert {:ok, _} = SigV4.verify(signed(date: fresh), "hi", @creds, max_skew: 900)
  end

  test "credential scope date must equal x-amz-date prefix" do
    c = signed(date: @date, scope_date: "20251231T235959Z")
    assert {:error, :mismatch} = SigV4.verify(c, "hi", @creds, now: @now)
  end

  test "host and x-amz-date must be signed" do
    c = signed(sign_hdrs: [{"host", "localhost"}])
    c = put_req_header(c, "x-amz-date", @date)
    assert {:error, :mismatch} = SigV4.verify(c, "hi", @creds, now: @now)
  end

  test "x-amz-content-sha256 must match the body unless UNSIGNED/STREAMING" do
    good = SigV4.sha256_hex("hi")
    ok = signed(payload_hash: good, extra: [{"x-amz-content-sha256", good}])
    assert {:ok, _} = SigV4.verify(ok, "hi", @creds, now: @now)

    # signature is valid over the claimed hash, but the body differs
    assert {:error, :mismatch} = SigV4.verify(ok, "tampered", @creds, now: @now)

    for h <- ["UNSIGNED-PAYLOAD", "STREAMING-AWS4-HMAC-SHA256-PAYLOAD"] do
      c = signed(payload_hash: h, extra: [{"x-amz-content-sha256", h}])
      assert {:ok, _} = SigV4.verify(c, "anything", @creds, now: @now)
    end
  end

  test "parse_auth refuses a segment without '=' as malformed" do
    assert {:error, :malformed} =
             SigV4.parse_auth("AWS4-HMAC-SHA256 Credential=A/20260101/us-east-1/s3/aws4_request, bare, SignedHeaders=host, Signature=ab")

    c =
      conn("GET", "/bkt", "")
      |> put_req_header("authorization", "AWS4-HMAC-SHA256 Credential=A/20260101/us-east-1/s3/aws4_request, bare, SignedHeaders=host, Signature=ab")

    assert %Plug.Conn{halted: false, state: :unset} = Router.call(c, Router.init(server: :unused, creds: @creds))
  end

  describe "S3 router integer parsing" do
    setup do
      name = :"w304_s3_#{System.unique_integer([:positive])}"
      start_supervised!({S3.Server, name: name})
      {:ok, o: Router.init(server: name, creds: @creds, min_part: 5)}
    end

    defp req(o, method, path, qs) do
      hs = [{"host", "localhost"}, {"x-amz-date", @date}]
      auth = SigV4.sign(%{method: method, path: path, query: qs, headers: hs, body: "",
                          access_key_id: "AKIDTEST", secret: "secretTEST", region: "us-east-1",
                          service: "s3", amz_date: @date})
      c = conn(method, path <> "?" <> qs, "")
      c = Enum.reduce(hs, c, fn {k, v}, c -> %{c | req_headers: c.req_headers ++ [{k, v}]} end)
      Router.call(put_req_header(c, "authorization", auth), o)
    end

    test "non-integer max-keys and partNumber answer InvalidArgument", %{o: o} do
      c = req(o, "GET", "/bkt", "max-keys=abc")
      assert c.status == 400 and c.resp_body =~ "InvalidArgument"
      c = req(o, "PUT", "/bkt/k", "uploadId=u1&partNumber=x1")
      assert c.status == 400 and c.resp_body =~ "InvalidArgument"
    end

    test "signed or negative max-keys answer InvalidArgument", %{o: o} do
      for qs <- ["max-keys=-1", "max-keys=%2B5", "max-keys=", "max-keys=1.5"] do
        c = req(o, "GET", "/bkt", qs)
        assert c.status == 400 and c.resp_body =~ "InvalidArgument", qs
      end
    end
  end
end

defmodule Smalt.AWS.W304DefaultCredsTest do
  use ExUnit.Case, async: false
  alias Smalt.AWS.SigV4

  test "default creds are refused unless allow_default_aws_creds is set" do
    prev = {Application.get_env(:smalt, :aws_creds), Application.get_env(:smalt, :allow_default_aws_creds)}
    Application.delete_env(:smalt, :aws_creds)

    on_exit(fn ->
      {c, a} = prev
      if c, do: Application.put_env(:smalt, :aws_creds, c), else: Application.delete_env(:smalt, :aws_creds)
      if is_nil(a), do: Application.delete_env(:smalt, :allow_default_aws_creds), else: Application.put_env(:smalt, :allow_default_aws_creds, a)
    end)

    Application.put_env(:smalt, :allow_default_aws_creds, false)
    assert SigV4.default_creds() == %{}
    Application.put_env(:smalt, :allow_default_aws_creds, true)
    assert SigV4.default_creds() == %{"AKIDLOCAL" => "secretLocal"}
  end
end
