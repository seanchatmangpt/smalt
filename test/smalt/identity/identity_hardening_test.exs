defmodule Smalt.Identity.IdentityHardeningTest do
  use ExUnit.Case, async: true

  import Plug.Test
  import Plug.Conn

  alias Smalt.Identity.{OidcAuthorize, OidcIdp, SamlIdp}

  @challenge "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"

  defp raw_deflate(data) do
    z = :zlib.open()
    :ok = :zlib.deflateInit(z, :default, :deflated, -15, 8, :default)
    out = IO.iodata_to_binary([:zlib.deflate(z, data, :finish)])
    :zlib.deflateEnd(z)
    :zlib.close(z)
    out
  end

  defp authorize_params(overrides) do
    Map.merge(
      %{
        "client_id" => "c1",
        "redirect_uri" => "http://127.0.0.1:9999/cb",
        "response_type" => "code",
        "scope" => "openid",
        "code_challenge" => @challenge,
        "code_challenge_method" => "S256"
      },
      overrides
    )
  end

  defp assert_hardened(conn) do
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    assert get_resp_header(conn, "pragma") == ["no-cache"]
    assert get_resp_header(conn, "x-frame-options") == ["DENY"]
    assert get_resp_header(conn, "content-security-policy") == ["frame-ancestors 'none'"]
  end

  describe "loopback host law" do
    test "lookalike hosts are refused, true loopbacks accepted" do
      refute SamlIdp.loopback_host?("127.0.0.1.evil.com")
      refute SamlIdp.loopback_host?("127.evil.com")
      refute SamlIdp.loopback_host?("128.0.0.1")
      refute SamlIdp.loopback_host?("::2")
      assert SamlIdp.loopback_host?("127.0.0.1")
      assert SamlIdp.loopback_host?("127.5.6.7")
      assert SamlIdp.loopback_host?("::1")
      assert SamlIdp.loopback_host?("[::1]")
      assert SamlIdp.loopback_host?("localhost")
    end

    test "SAML ACS and OIDC redirect_uri refuse 127.0.0.1.evil.com" do
      assert {:error, "ACS_NOT_LOOPBACK"} = SamlIdp.validate_acs("https://127.0.0.1.evil.com/acs")
      assert {:error, {400, "invalid_request", _}} =
               OidcAuthorize.validate_redirect_uri("https://127.0.0.1.evil.com/cb")

      assert :ok = SamlIdp.validate_acs("http://127.0.0.1:1234/acs")
      assert :ok = OidcAuthorize.validate_redirect_uri("http://127.0.0.1:1234/cb")
    end

    test "control characters in ACS / redirect_uri are refused" do
      assert {:error, "INVALID_ACS"} = SamlIdp.validate_acs("http://127.0.0.1/a\r\nX: y")

      assert {:error, {400, "invalid_request", _}} =
               OidcAuthorize.validate_redirect_uri("http://127.0.0.1/cb\r\nSet-Cookie: x=1")
    end
  end

  describe "SAML request size bounds" do
    test "inflate bomb is refused" do
      bomb = raw_deflate(String.duplicate("A", 2 * 1024 * 1024))
      assert byte_size(bomb) < 65_536
      assert {:error, "UNPARSEABLE_SAML_REQUEST"} = SamlIdp.decode_request(Base.encode64(bomb))
    end

    test "oversized base64 is refused" do
      big = Base.encode64(:binary.copy("x", 70_000))
      assert {:error, "SAML_REQUEST_TOO_LARGE"} = SamlIdp.decode_request(big)
    end

    test "small deflated request still inflates" do
      xml = "<samlp:AuthnRequest ID=\"_a\"/>"
      assert {:ok, ^xml} = SamlIdp.decode_request(Base.encode64(raw_deflate(xml)))
    end

    test "router body over 64 KiB is rejected by the parser" do
      body = "SAMLRequest=" <> String.duplicate("A", 70_000)

      assert_raise Plug.Parsers.RequestTooLargeError, fn ->
        conn(:post, "/sso", body)
        |> put_req_header("content-type", "application/x-www-form-urlencoded")
        |> SamlIdp.call(SamlIdp.init([]))
      end
    end
  end

  describe "response headers" do
    test "SAML typed error carries no-store and anti-framing headers" do
      conn = conn(:get, "/sso") |> SamlIdp.call(SamlIdp.init([]))
      assert conn.status == 400
      assert_hardened(conn)
    end

    test "OIDC consent form carries no-store and anti-framing headers" do
      conn =
        conn(:get, "/organizations/authorize", authorize_params(%{}))
        |> OidcIdp.call(OidcIdp.init([]))

      assert conn.status == 200
      assert_hardened(conn)
    end

    test "OIDC token error response carries no-store headers" do
      conn =
        conn(:post, "/organizations/oauth2/v2.0/token", %{
          "grant_type" => "authorization_code",
          "code" => "nope"
        })
        |> OidcIdp.call(OidcIdp.init([]))

      assert conn.status == 400
      assert_hardened(conn)
    end
  end

  describe "PKCE" do
    test "missing code_challenge_method is refused, never defaulted to plain" do
      params = Map.delete(authorize_params(%{}), "code_challenge_method")
      assert {:error, {400, "invalid_request", _}} = OidcAuthorize.validate_authorize(params)

      conn = conn(:get, "/organizations/authorize", params) |> OidcIdp.call(OidcIdp.init([]))
      assert conn.status == 400
    end

    test "S256 accepted; explicit plain remains accepted (pinned by integration tests)" do
      assert :ok = OidcAuthorize.validate_authorize(authorize_params(%{}))

      assert :ok =
               OidcAuthorize.validate_authorize(authorize_params(%{"code_challenge_method" => "plain"}))
    end
  end

  describe "error hygiene" do
    test "oidc_idp.ex no longer interpolates inspect(reason) into error_description" do
      src = File.read!(Path.join(File.cwd!(), "lib/smalt/identity/oidc_idp.ex"))
      refute src =~ ~s|"server_error", inspect(|
    end
  end
end
