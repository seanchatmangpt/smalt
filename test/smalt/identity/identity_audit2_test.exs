defmodule Smalt.Identity.IdentityAudit2Test do
  use ExUnit.Case, async: true

  import Plug.Test
  import Plug.Conn

  alias Smalt.Identity.{OidcAuthorize, OidcIdp}

  @verifier "audit2-plain-verifier-0123456789-abcdefghijklmnopqrstuvwxyz"

  defp call(conn), do: OidcIdp.call(conn, OidcIdp.init([]))

  defp params(overrides) do
    Map.merge(
      %{
        "client_id" => "audit2-client",
        "redirect_uri" => "http://127.0.0.1:9999/cb",
        "response_type" => "code",
        "scope" => "openid",
        "code_challenge" => @verifier,
        "code_challenge_method" => "plain",
        "nonce" => "n-audit2"
      },
      overrides
    )
  end

  defp consent(p), do: call(conn(:post, "/organizations/authorize", p))

  defp location_query(conn) do
    [loc] = get_resp_header(conn, "location")
    {loc, loc |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()}
  end

  describe "redirect and header injection" do
    test "CRLF in state is percent-encoded; no raw control byte reaches Location" do
      conn = consent(params(%{"state" => "s1\r\nSet-Cookie: pwn=1"}))
      assert conn.status == 302
      {loc, q} = location_query(conn)
      refute String.match?(loc, ~r/[\x00-\x1f\x7f]/)
      assert q["state"] == "s1\r\nSet-Cookie: pwn=1"
      assert get_resp_header(conn, "set-cookie") == []
    end

    test "userinfo trick host (127.0.0.1@evil.com) is refused" do
      conn = consent(params(%{"redirect_uri" => "http://127.0.0.1@evil.example/cb"}))
      assert conn.status == 400
      assert get_resp_header(conn, "location") == []
    end

    test "non-http scheme and relative redirect_uri are refused" do
      for uri <- ["javascript://127.0.0.1/%0aalert(1)", "//127.0.0.1/cb", "/cb", "ftp://127.0.0.1/cb"] do
        assert {:error, {400, "invalid_request", _}} = OidcAuthorize.validate_redirect_uri(uri),
               "accepted #{inspect(uri)}"
      end
    end

    test "302 and error responses both carry anti-caching/anti-framing headers" do
      ok = consent(params(%{}))
      bad = consent(params(%{"response_type" => "token"}))

      for c <- [ok, bad] do
        assert get_resp_header(c, "cache-control") == ["no-store"]
        assert get_resp_header(c, "x-frame-options") == ["DENY"]
        assert get_resp_header(c, "x-content-type-options") == ["nosniff"]
      end

      assert bad.status == 400
    end
  end

  describe "consent form escaping" do
    test "hostile client_id cannot break out of the attribute or element" do
      evil = ~S|"><script>alert(1)</script>|
      conn = call(conn(:get, "/organizations/authorize", params(%{"client_id" => evil})))
      assert conn.status == 200
      refute conn.resp_body =~ "<script>"
      assert conn.resp_body =~ "&lt;script&gt;"
    end
  end

  describe "code redemption: PKCE, replay, nonce" do
    defp redeem(code, verifier) do
      call(
        conn(:post, "/organizations/oauth2/v2.0/token", %{
          "grant_type" => "authorization_code",
          "code" => code,
          "client_id" => "audit2-client",
          "redirect_uri" => "http://127.0.0.1:9999/cb",
          "code_verifier" => verifier
        })
      )
    end

    defp mint_code do
      conn = consent(params(%{}))
      {_loc, q} = location_query(conn)
      q["code"]
    end

    test "wrong verifier is refused; missing verifier is refused" do
      code = mint_code()
      assert redeem(code, "wrong-verifier").status == 400

      code2 = mint_code()

      conn =
        call(
          conn(:post, "/organizations/oauth2/v2.0/token", %{
            "grant_type" => "authorization_code",
            "code" => code2,
            "client_id" => "audit2-client",
            "redirect_uri" => "http://127.0.0.1:9999/cb"
          })
        )

      assert conn.status == 400
    end

    test "right verifier redeems once; replay is invalid_grant; nonce is bound" do
      code = mint_code()
      ok = redeem(code, @verifier)
      assert ok.status == 200

      [_h, payload, _s] = Jason.decode!(ok.resp_body)["id_token"] |> String.split(".")
      claims = payload |> Base.url_decode64!(padding: false) |> Jason.decode!()
      assert claims["nonce"] == "n-audit2"
      assert claims["aud"] == "audit2-client"

      replay = redeem(code, @verifier)
      assert replay.status == 400
      assert Jason.decode!(replay.resp_body)["error"] == "invalid_grant"
    end

    test "redirect_uri mismatch at redemption is refused" do
      code = mint_code()

      conn =
        call(
          conn(:post, "/organizations/oauth2/v2.0/token", %{
            "grant_type" => "authorization_code",
            "code" => code,
            "client_id" => "audit2-client",
            "redirect_uri" => "http://127.0.0.1:1/other",
            "code_verifier" => @verifier
          })
        )

      assert conn.status == 400
    end

    test "redirect_uri with a fragment is refused (RFC 6749 3.1.2)" do
      assert {:error, {400, "invalid_request", _}} =
               OidcAuthorize.validate_redirect_uri("http://127.0.0.1:9999/cb#frag")

      conn = consent(params(%{"redirect_uri" => "http://127.0.0.1:9999/cb#frag"}))
      assert conn.status == 400
      assert get_resp_header(conn, "location") == []
    end

    test "omitted client_id is refused for a bound code; Basic header redeems" do
      code = mint_code()

      omitted =
        call(
          conn(:post, "/organizations/oauth2/v2.0/token", %{
            "grant_type" => "authorization_code",
            "code" => code,
            "redirect_uri" => "http://127.0.0.1:9999/cb",
            "code_verifier" => @verifier
          })
        )

      assert omitted.status == 400
      assert Jason.decode!(omitted.resp_body)["error"] == "invalid_client"

      code2 = mint_code()
      basic = Base.encode64("audit2-client:")

      ok =
        conn(:post, "/organizations/oauth2/v2.0/token", %{
          "grant_type" => "authorization_code",
          "code" => code2,
          "redirect_uri" => "http://127.0.0.1:9999/cb",
          "code_verifier" => @verifier
        })
        |> put_req_header("authorization", "Basic " <> basic)
        |> call()

      assert ok.status == 200

      code3 = mint_code()

      wrong =
        conn(:post, "/organizations/oauth2/v2.0/token", %{
          "grant_type" => "authorization_code",
          "code" => code3,
          "redirect_uri" => "http://127.0.0.1:9999/cb",
          "code_verifier" => @verifier
        })
        |> put_req_header("authorization", "Basic " <> Base.encode64("other-client:"))
        |> call()

      assert wrong.status == 400
    end

    test "bad grant_type does not consume the code" do
      code = mint_code()

      bad =
        call(
          conn(:post, "/organizations/oauth2/v2.0/token", %{
            "grant_type" => "password",
            "code" => code,
            "client_id" => "audit2-client"
          })
        )

      assert bad.status == 400
      assert Jason.decode!(bad.resp_body)["error"] == "unsupported_grant_type"
      assert redeem(code, @verifier).status == 200
    end

    test "refresh token reuse revokes the family" do
      code = mint_code()
      ok = redeem(code, @verifier)
      rt = Jason.decode!(ok.resp_body)["refresh_token"]

      refresh = fn t ->
        call(
          conn(:post, "/organizations/oauth2/v2.0/token", %{
            "grant_type" => "refresh_token",
            "refresh_token" => t,
            "client_id" => "audit2-client"
          })
        )
      end

      first = refresh.(rt)
      assert first.status == 200
      rt2 = Jason.decode!(first.resp_body)["refresh_token"]

      assert refresh.(rt).status == 400
      assert refresh.(rt2).status == 400
    end
  end
end
