defmodule Smalt.Raid.WireAuth do
  @moduledoc """
  Cloud-shaped request signing for `Smalt.Raid.WireHttpBackend`, and the matching
  verifier used by wire servers.

  These are SHAPED after the real schemes (not wire-compatible with the live
  clouds): `:aws` SigV4 (`AWS4-HMAC-SHA256`), `:gcp` V4 (`GOOG4-HMAC-SHA256`),
  `:azure` Blob SharedKey (`SharedKey account:base64(hmac)`), `:oci` HTTP-signature
  (`Signature version="1",keyId=...,algorithm="hmac-sha256"`).

  Credentials are `%{access_key: binary, secret: binary, region: binary | nil}`. The
  body is not signed directly: the signature covers the claimed
  `x-content-sha256` header; servers re-hash the body after reading it.
  """

  alias Smalt.AWS.SigV4

  @type cloud :: :aws | :azure | :gcp | :oci
  @type req :: %{
          method: String.t(),
          host: String.t(),
          path: String.t(),
          content_sha256: String.t(),
          content_length: non_neg_integer(),
          date: String.t()
        }

  @doc "Name of the date header each cloud shape uses."
  @spec date_header(cloud()) :: String.t()
  def date_header(:aws), do: "x-amz-date"
  def date_header(:gcp), do: "x-goog-date"
  def date_header(:azure), do: "x-ms-date"
  def date_header(:oci), do: "x-date"

  @doc "Compact UTC timestamp `YYYYMMDDTHHMMSSZ`."
  @spec stamp(DateTime.t()) :: String.t()
  def stamp(dt \\ DateTime.utc_now()), do: Calendar.strftime(dt, "%Y%m%dT%H%M%SZ")

  @doc "Lowercase hex SHA-256."
  @spec sha256_hex(iodata()) :: String.t()
  def sha256_hex(data), do: SigV4.sha256_hex(data)

  @doc "Headers to attach to a request: authorization, date header, x-content-sha256."
  @spec sign(cloud(), map(), req()) :: [{String.t(), String.t()}]
  def sign(cloud, creds, req) do
    [
      {"authorization", authorization(cloud, creds, req)},
      {date_header(cloud), req.date},
      {"x-content-sha256", req.content_sha256}
    ]
  end

  @doc """
  Verifies a request's lowercase-keyed `headers` map. `lookup` maps an access key id
  to `{:ok, secret}` or `:error`. Returns `:ok`, `{:error, 401}` (no Authorization
  header) or `{:error, 403}` (unknown/dev key, malformed or mismatching signature).
  """
  @spec verify(cloud(), (binary() -> {:ok, binary()} | :error), req(), %{
          optional(String.t()) => String.t()
        }) :: :ok | {:error, 401 | 403}
  def verify(cloud, lookup, req, headers) do
    case Map.get(headers, "authorization") do
      nil ->
        {:error, 401}

      auth ->
        with {:ok, id} <- credential_id(cloud, auth),
             {:ok, secret} <- lookup.(id),
             date when is_binary(date) <- Map.get(headers, date_header(cloud)) do
          expected =
            authorization(cloud, %{access_key: id, secret: secret}, %{req | date: date})

          if byte_size(expected) == byte_size(auth) and :crypto.hash_equals(expected, auth),
            do: :ok,
            else: {:error, 403}
        else
          _ -> {:error, 403}
        end
    end
  end

  # --- schemes ---

  defp authorization(:aws, creds, req),
    do: v4(creds, req, "AWS4-HMAC-SHA256", "AWS4", "aws4_request", "s3", "x-amz-date", "us-east-1")

  defp authorization(:gcp, creds, req),
    do: v4(creds, req, "GOOG4-HMAC-SHA256", "GOOG4", "goog4_request", "storage", "x-goog-date", "auto")

  defp authorization(:azure, creds, req) do
    key =
      case Base.decode64(creds.secret) do
        {:ok, k} -> k
        :error -> creds.secret
      end

    sts =
      Enum.join(
        [
          req.method,
          to_string(req.content_length),
          req.content_sha256,
          "x-ms-date:" <> req.date,
          "/" <> creds.access_key <> req.path
        ],
        "\n"
      )

    "SharedKey #{creds.access_key}:#{Base.encode64(hmac(key, sts))}"
  end

  defp authorization(:oci, creds, req) do
    headers = "(request-target) host x-date x-content-sha256 content-length"

    sts =
      Enum.join(
        [
          "(request-target): #{String.downcase(req.method)} #{req.path}",
          "host: #{req.host}",
          "x-date: #{req.date}",
          "x-content-sha256: #{req.content_sha256}",
          "content-length: #{req.content_length}"
        ],
        "\n"
      )

    sig = Base.encode64(hmac(creds.secret, sts))

    ~s(Signature version="1",keyId="#{creds.access_key}",algorithm="hmac-sha256",) <>
      ~s(headers="#{headers}",signature="#{sig}")
  end

  defp v4(creds, req, algo, key_prefix, term, service, date_hdr, default_region) do
    region = Map.get(creds, :region) || default_region
    datestamp = binary_part(req.date, 0, 8)

    vals = %{
      "host" => req.host || "",
      date_hdr => req.date,
      "x-content-sha256" => req.content_sha256
    }

    names = vals |> Map.keys() |> Enum.sort()

    # Canonical request delegated to Smalt.AWS.SigV4 ("s3" mode: single path
    # encoding, no double-encode); both signer and verifier use this same path.
    creq =
      SigV4.canonical_request(
        req.method,
        req.path,
        "",
        Enum.to_list(vals),
        names,
        req.content_sha256,
        "s3"
      )

    scope = Enum.join([datestamp, region, service, term], "/")

    sts =
      if algo == "AWS4-HMAC-SHA256",
        do: SigV4.string_to_sign(req.date, scope, creq),
        else: Enum.join([algo, req.date, scope, sha256_hex(creq)], "\n")

    signing_key =
      if key_prefix == "AWS4" do
        SigV4.signing_key(creds.secret, datestamp, region, service)
      else
        Enum.reduce([datestamp, region, service, term], key_prefix <> creds.secret, fn d, k ->
          hmac(k, d)
        end)
      end

    sig = Base.encode16(hmac(signing_key, sts), case: :lower)

    "#{algo} Credential=#{creds.access_key}/#{scope}, " <>
      "SignedHeaders=#{Enum.join(names, ";")}, Signature=#{sig}"
  end

  defp credential_id(cloud, auth) when cloud in [:aws, :gcp] do
    case Regex.run(~r/Credential=([^\/]+)\//, auth) do
      [_, id] -> {:ok, id}
      _ -> :error
    end
  end

  defp credential_id(:azure, auth) do
    case Regex.run(~r/^SharedKey ([^:]+):/, auth) do
      [_, id] -> {:ok, id}
      _ -> :error
    end
  end

  defp credential_id(:oci, auth) do
    case Regex.run(~r/keyId="([^"]+)"/, auth) do
      [_, id] -> {:ok, id}
      _ -> :error
    end
  end

  defp hmac(key, data), do: :crypto.mac(:hmac, :sha256, key, data)
end
