defmodule Smalt.Aoq.DcatUriGuard do
  @moduledoc """
  Pure, zero-I/O fail-closed guard for ontology URIs and opaque identifiers.

  Refusal code `0xE812` enforces:
  - No `DCAT` namespace URIs (`:dcat_forbidden`).
  - Only approved public W3C/IEEE non-DCAT ontology prefixes and opaque URI
    schemes are accepted (`:private_ontology_iri_forbidden` otherwise).
  - Non-binary, invalid UTF-8, malformed percent-encoded, or empty inputs are
    rejected (`:invalid_uri`).
  """

  @refusal_code 0xE812

  @dcat_patterns [
    "w3.org/ns/dcat",
    "ns/dcat#",
    "ns/dcat/",
    "ns/dcat",
    "dcat:",
    "/dcat#",
    "/dcat/",
    "#dcat"
  ]

  @allowed_prefixes [
    "http://www.w3.org/ns/prov#",
    "http://www.w3.org/ns/shacl#",
    "http://www.w3.org/ns/odrl/2/",
    "http://www.w3.org/2006/time#",
    "http://www.w3.org/ns/earl#",
    "http://qudt.org/schema/qudt/",
    "https://www.w3.org/ns/prov#",
    "urn:uuid:",
    "urn:oid:",
    "ni:///sha-512;",
    "did:"
  ]

  @type refusal_reason :: :invalid_uri | :dcat_forbidden | :private_ontology_iri_forbidden

  @doc """
  Validates a URI binary against the `0xE812` non-DCAT public-ontology policy.

  Normalizes by trimming whitespace, lowercasing, and running a single safe
  `URI.decode/1` pass before matching.
  """
  @spec validate_uri(term()) :: :ok | {:error, {:refusal, 0xE812, refusal_reason()}}
  def validate_uri(uri) when is_binary(uri) do
    with true <- String.valid?(uri),
         trimmed = String.trim(uri),
         false <- trimmed == "",
         lowercased = String.downcase(trimmed),
         {:ok, decoded} <- safe_uri_decode(lowercased),
         true <- String.valid?(decoded),
         normalized = decoded |> String.trim() |> String.downcase(),
         false <- normalized == "" do
      cond do
        dcat_uri?(lowercased) or dcat_uri?(normalized) ->
          {:error, {:refusal, @refusal_code, :dcat_forbidden}}

        String.starts_with?(normalized, @allowed_prefixes) ->
          :ok

        true ->
          {:error, {:refusal, @refusal_code, :private_ontology_iri_forbidden}}
      end
    else
      _ -> {:error, {:refusal, @refusal_code, :invalid_uri}}
    end
  end

  def validate_uri(_other), do: {:error, {:refusal, @refusal_code, :invalid_uri}}

  defp safe_uri_decode(str) do
    {:ok, URI.decode(str)}
  rescue
    ArgumentError -> {:error, :invalid_uri}
  end

  defp dcat_uri?(str) do
    String.contains?(str, @dcat_patterns)
  end
end
