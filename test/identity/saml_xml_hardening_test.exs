defmodule Smalt.Identity.SamlXmlHardeningTest do
  @moduledoc """
  V2611-4785..4787 court: XML intake hardening (DOCTYPE bomb, SYSTEM XXE,
  oversize), XML-signature-wrapping refusal on the LogoutRequest path, and
  duplicate/sibling-root refusal. Real xmerl, real RSA-SHA256 signing with the
  IdP dev key, Plug.Test against `Smalt.Identity.SamlIdp`. No mocks; the one
  bounded wait is a `Task.yield` deadline around the bomb parse.
  """

  use ExUnit.Case, async: false

  import Plug.Test

  alias Smalt.Identity.SamlIdp
  alias Smalt.Identity.SamlSlo

  @name_id "hardening-user"
  @index "idx-1"

  setup do
    SamlSlo.reset_for_test()
    SamlSlo.record_session(@name_id, @index)
    :ok
  end

  defp signed_request, do: SamlSlo.logout_request_xml(@name_id, [@index])

  defp strip_signature(xml), do: Regex.replace(~r/<ds:Signature\b.*<\/ds:Signature>/s, xml, "")

  defp post(path, xml) do
    :post
    |> conn(path, %{"SAMLRequest" => Base.encode64(xml)})
    |> SamlIdp.call(SamlIdp.init([]))
  end

  defp error_of(conn), do: Jason.decode!(conn.resp_body)["error"]

  defp session_alive?, do: @index in SamlSlo.session_indexes(@name_id)

  defp bomb do
    """
    <?xml version="1.0"?>
    <!DOCTYPE lolz [
      <!ENTITY lol "lol">
      <!ENTITY lol2 "&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;">
      <!ENTITY lol3 "&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;">
    ]>
    <samlp:LogoutRequest xmlns:samlp="urn:oasis:names:tc:SAML:2.0:protocol" ID="_b">&lol3;</samlp:LogoutRequest>
    """
  end

  defp xxe do
    """
    <?xml version="1.0"?>
    <!DOCTYPE r [<!ENTITY x SYSTEM "file:///etc/passwd">]>
    <samlp:LogoutRequest xmlns:samlp="urn:oasis:names:tc:SAML:2.0:protocol" ID="_x">&x;</samlp:LogoutRequest>
    """
  end

  defp resign_signed_info(xml, fun) do
    [_, si] = Regex.run(~r/(<ds:SignedInfo\b.*<\/ds:SignedInfo>)/s, xml)
    new_si = fun.(si)
    key = SamlIdp.signing_material().key

    sig =
      new_si |> SamlSlo.canonicalize_exc() |> :public_key.sign(:sha256, key) |> Base.encode64()

    xml
    |> String.replace(si, new_si)
    |> then(
      &Regex.replace(
        ~r/<ds:SignatureValue>[^<]*<\/ds:SignatureValue>/,
        &1,
        "<ds:SignatureValue>#{sig}</ds:SignatureValue>"
      )
    )
  end

  describe "guard_xml / safe_scan" do
    test "DOCTYPE entity bomb is refused within a deadline" do
      task = Task.async(fn -> SamlSlo.safe_scan(bomb()) end)
      result = Task.yield(task, 5_000) || Task.shutdown(task, :brutal_kill)
      assert {:ok, {:error, :doctype_refused}} = result
    end

    test "SYSTEM XXE is refused" do
      assert {:error, :doctype_refused} = SamlSlo.safe_scan(xxe())
      assert {:error, _} = SamlSlo.parse_logout_request(xxe())
    end

    test "oversize and invalid UTF-8 are refused" do
      big = "<a>" <> String.duplicate("x", 262_144) <> "</a>"
      assert {:error, :xml_too_large} = SamlSlo.guard_xml(big)
      assert {:error, :invalid_utf8} = SamlSlo.guard_xml(<<"<a>", 0xFF, "</a>">>)
      assert :ok = SamlSlo.guard_xml("<a/>")
    end

    test "UTF-16 declaration hiding a DOCTYPE is refused on encoding" do
      xml = ~s(<?xml version="1.0" encoding="UTF-16"?><!DOCTYPE r [<!ENTITY x "y">]><a/>)
      assert {:error, :unsupported_encoding} = SamlSlo.guard_xml(xml)
      assert {:error, :unsupported_encoding} = SamlSlo.safe_scan(xml)
      assert {:error, _} = SamlSlo.parse_logout_request(xml)
      assert :ok = SamlSlo.guard_xml(~s(<?xml version="1.0" encoding="utf-8"?><a/>))
      assert :ok = SamlSlo.guard_xml(~s(<?xml version='1.0' encoding='UTF-8'?><a/>))
    end

    test "NUL bytes are refused, including real UTF-16LE bytes" do
      assert {:error, :nul_byte} = SamlSlo.guard_xml(<<"<a>", 0, "</a>">>)
      utf16 = :unicode.characters_to_binary("<a/>", :utf8, {:utf16, :little})
      assert {:error, :nul_byte} = SamlSlo.safe_scan(utf16)
    end

    test "canonicalize_checked returns an error tuple instead of raising" do
      assert {:error, :doctype_refused} = SamlSlo.canonicalize_checked("<!DOCTYPE r><a/>")
      assert {:error, :nul_byte} = SamlSlo.canonicalize_exc_checked(<<"<a>", 0, "</a>">>)
      assert {:ok, "<a></a>"} = SamlSlo.canonicalize_checked("<a/>")
    end

    test "verify_enveloped_signature on unscannable XML returns an error, never raises" do
      xml =
        ~s(<a><Signature><SignedInfo><DigestValue>AA==</DigestValue></SignedInfo></Signature>) <>
          <<0>> <> "</a>"

      assert {:error, _} = SamlSlo.verify_enveloped_signature(xml, ~r/(<a>.*<\/a>)/s)
    end

    test "HTTP: bomb, XXE, oversize on /slo are typed 400s and keep the session" do
      for xml <- [bomb(), xxe()] do
        conn = post("/slo", xml)
        assert conn.status == 400
        assert error_of(conn) == "UNPARSEABLE_LOGOUT_REQUEST"
      end

      # Oversize fires the PRE-parse size fence (SamlIdp.decode_request refuses
      # SAML_REQUEST_TOO_LARGE before any XML parse — bomb defense-first ordering),
      # so oversize is typed TOO_LARGE, not UNPARSEABLE.
      oversize = "<a>" <> String.duplicate("x", 300_000) <> "</a>"
      conn = post("/slo", oversize)
      assert conn.status == 400
      assert error_of(conn) == "SAML_REQUEST_TOO_LARGE"

      assert session_alive?()
    end

    test "AuthnRequest with DOCTYPE is refused on /sso" do
      xml = """
      <!DOCTYPE r [<!ENTITY x SYSTEM "file:///etc/passwd">]>
      <samlp:AuthnRequest xmlns:samlp="urn:oasis:names:tc:SAML:2.0:protocol" ID="_a" AssertionConsumerServiceURL="http://127.0.0.1:1/acs">&x;</samlp:AuthnRequest>
      """

      conn = post("/sso", xml)
      assert conn.status == 400
      assert error_of(conn) == "UNPARSEABLE_SAML_REQUEST"
    end
  end

  describe "signature wrapping" do
    test "a correctly signed LogoutRequest verifies and is consumed (control)" do
      assert :ok = SamlSlo.verify_logout_signature(signed_request())
      conn = post("/slo", signed_request())
      assert conn.status == 200
      refute session_alive?()
    end

    test "nested LogoutRequest wrapping the signed one is refused" do
      signed = signed_request()

      wrapped =
        ~s(<samlp:LogoutRequest xmlns:samlp="urn:oasis:names:tc:SAML:2.0:protocol" xmlns:saml="urn:oasis:names:tc:SAML:2.0:assertion" ID="_evil"><saml:NameID>#{@name_id}</saml:NameID>) <>
          signed <> ~s(</samlp:LogoutRequest>)

      assert {:error, _} = SamlSlo.parse_logout_request(wrapped)
      conn = post("/slo", wrapped)
      assert conn.status == 400
      assert session_alive?()
    end

    test "Signature moved off the root's direct children is refused" do
      signed = signed_request()
      [sig] = Regex.run(~r/<ds:Signature\b.*<\/ds:Signature>/s, signed)

      moved =
        signed
        |> String.replace(sig, "")
        |> String.replace(
          "<saml:NameID>#{@name_id}</saml:NameID>",
          "<saml:NameID>#{@name_id}#{sig}</saml:NameID>"
        )

      assert {:error, :signature_placement} = SamlSlo.verify_logout_signature(moved)
      conn = post("/slo", moved)
      assert conn.status == 400
      assert error_of(conn) == "INVALID_SIGNATURE"
      assert session_alive?()
    end

    test "Reference URI not bound to the root ID is refused even with a validly re-signed SignedInfo" do
      forged =
        resign_signed_info(signed_request(), fn si ->
          Regex.replace(~r/URI="#[^"]*"/, si, ~s(URI="#_other"))
        end)

      assert {:error, :reference_mismatch} = SamlSlo.verify_logout_signature(forged)
      conn = post("/slo", forged)
      assert conn.status == 400
      assert error_of(conn) == "INVALID_SIGNATURE"
      assert session_alive?()
    end

    test "unsigned LogoutRequest is accepted (pinned current law: WantAuthnRequestsSigned=false)" do
      conn = post("/slo", strip_signature(signed_request()))
      assert conn.status == 200
      refute session_alive?()
    end

    test "garbage Signature decoy on an unsigned request -> INVALID_SIGNATURE" do
      decoy =
        String.replace(
          strip_signature(signed_request()),
          "</saml:Issuer>",
          ~s(</saml:Issuer><ds:Signature xmlns:ds="http://www.w3.org/2000/09/xmldsig#">garbage</ds:Signature>)
        )

      conn = post("/slo", decoy)
      assert conn.status == 400
      assert error_of(conn) == "INVALID_SIGNATURE"
      assert session_alive?()
    end
  end

  describe "duplicate / sibling roots" do
    test "sibling roots return {:error, _} without crashing" do
      two = strip_signature(signed_request()) <> strip_signature(signed_request())
      assert {:error, _} = SamlSlo.parse_logout_request(two)
      assert {:error, _} = SamlSlo.verify_logout_signature(two)
      assert post("/slo", two).status == 400
      assert session_alive?()
    end

    test "trailing content after the root is refused" do
      # U+2003 EM SPACE as explicit UTF-8 bytes (E2 80 83) so the literal is unambiguous.
      em_space = <<0xE2, 0x80, 0x83>>
      assert String.codepoints(em_space) == [<<0x2003::utf8>>]

      assert {:error, :trailing_content} = SamlSlo.safe_scan("<LogoutRequest/>junk")
      assert {:error, :trailing_content} = SamlSlo.safe_scan("<LogoutRequest/><LogoutRequest/>")
      assert {:ok, _} = SamlSlo.safe_scan("<LogoutRequest/>\n  ")
      # Unicode whitespace is not XML whitespace (xmerl: space/tab/CR/LF only).
      assert {:error, :trailing_content} = SamlSlo.safe_scan("<LogoutRequest/>" <> em_space)
      assert {:error, :trailing_content} = SamlSlo.safe_scan(<<"<LogoutRequest/>", 0xC2, 0x85>>)
    end

    test "nested duplicate LogoutRequest is refused" do
      inner = strip_signature(signed_request())

      dup =
        ~s(<samlp:LogoutRequest xmlns:samlp="urn:oasis:names:tc:SAML:2.0:protocol" ID="_o">) <>
          inner <> ~s(</samlp:LogoutRequest>)

      assert {:error, _} = SamlSlo.parse_logout_request(dup)
    end

    test "SessionIndex is read from direct children only" do
      xml =
        ~s(<samlp:LogoutRequest xmlns:samlp="urn:oasis:names:tc:SAML:2.0:protocol" xmlns:saml="urn:oasis:names:tc:SAML:2.0:assertion" ID="_s" Version="2.0"><saml:Issuer>i</saml:Issuer><saml:NameID>#{@name_id}</saml:NameID><samlp:SessionIndex>#{@index}</samlp:SessionIndex><saml:Extra><samlp:SessionIndex>hidden</samlp:SessionIndex></saml:Extra></samlp:LogoutRequest>)

      assert {:ok, %{session_indexes: [@index]}} = SamlSlo.parse_logout_request(xml)
    end
  end
end
