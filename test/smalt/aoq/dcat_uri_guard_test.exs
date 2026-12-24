defmodule Smalt.Aoq.DcatUriGuardTest do
  use ExUnit.Case, async: true

  alias Smalt.Aoq.DcatUriGuard

  describe "validate_uri/1 positive (allowed public ontologies and schemes)" do
    for uri <- [
          "http://www.w3.org/ns/prov#Entity",
          "http://www.w3.org/ns/shacl#NodeShape",
          "http://www.w3.org/ns/odrl/2/Policy",
          "http://www.w3.org/2006/time#Instant",
          "http://www.w3.org/ns/earl#Assertion",
          "http://qudt.org/schema/qudt/QuantityKind",
          "urn:oid:2.16.840.1.101.3.4.2.3",
          "ni:///sha-512;#{String.duplicate("A", 86)}",
          "did:key:z6MkhaXgBZDvotDkL5257faiztiGiC2QtKLGpbnnEGta2doK"
        ] do
      test "accepts #{uri}" do
        assert :ok = DcatUriGuard.validate_uri(unquote(uri))
      end
    end
  end

  describe "validate_uri/1 red witnesses (fail-closed 0xE812)" do
    test "rejects http DCAT Dataset URI" do
      assert {:error, {:refusal, 0xE812, :dcat_forbidden}} =
               DcatUriGuard.validate_uri("http://www.w3.org/ns/dcat#Dataset")
    end

    test "rejects https DCAT Catalog URI" do
      assert {:error, {:refusal, 0xE812, :dcat_forbidden}} =
               DcatUriGuard.validate_uri("https://www.w3.org/ns/dcat#Catalog")
    end

    test "rejects percent-encoded DCAT URI" do
      assert {:error, {:refusal, 0xE812, :dcat_forbidden}} =
               DcatUriGuard.validate_uri("http://www.w3.org/ns/%64cat#Dataset")
    end

    test "rejects uppercase DCAT URI" do
      assert {:error, {:refusal, 0xE812, :dcat_forbidden}} =
               DcatUriGuard.validate_uri("HTTP://WWW.W3.ORG/NS/DCAT#Dataset")
    end

    test "rejects private ontology IRI" do
      assert {:error, {:refusal, 0xE812, :private_ontology_iri_forbidden}} =
               DcatUriGuard.validate_uri("https://my-private.example/ns#")
    end

    test "rejects empty string URI" do
      assert {:error, {:refusal, 0xE812, :invalid_uri}} =
               DcatUriGuard.validate_uri("")
    end

    test "rejects nil URI" do
      assert {:error, {:refusal, 0xE812, :invalid_uri}} =
               DcatUriGuard.validate_uri(nil)
    end
  end
end
