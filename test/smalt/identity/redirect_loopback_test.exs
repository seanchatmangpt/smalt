defmodule Smalt.Identity.RedirectLoopbackTest do
  use ExUnit.Case, async: true

  alias Smalt.Identity.{OidcAuthorize, SamlIdp}

  @refused [
    "https://127.attacker.com/cb",
    "http://127.attacker.com/cb",
    "https://127.0.0.1.evil.com/cb",
    "https://127.1.2.3.example.org/cb"
  ]

  @accepted [
    "http://127.0.0.1/cb",
    "https://127.0.0.1/cb",
    "http://127.0.0.1:8080/cb",
    "http://127.5.6.7/cb",
    "http://localhost/cb",
    "http://localhost:3000/cb",
    "http://[::1]/cb",
    "http://[::1]:3000/cb"
  ]

  test "OIDC validate_redirect_uri refuses look-alike 127.* hostnames" do
    for uri <- @refused do
      assert {:error, {400, "invalid_request", _}} = OidcAuthorize.validate_redirect_uri(uri),
             "expected refusal for #{uri}"
    end
  end

  test "OIDC validate_redirect_uri accepts genuine loopback" do
    for uri <- @accepted do
      assert :ok = OidcAuthorize.validate_redirect_uri(uri), "expected accept for #{uri}"
    end
  end

  test "SAML validate_acs refuses look-alike 127.* hostnames" do
    for uri <- @refused do
      assert {:error, "ACS_NOT_LOOPBACK"} = SamlIdp.validate_acs(uri),
             "expected refusal for #{uri}"
    end
  end

  test "SAML validate_acs accepts genuine loopback" do
    for uri <- @accepted do
      assert :ok = SamlIdp.validate_acs(uri), "expected accept for #{uri}"
    end
  end
end
