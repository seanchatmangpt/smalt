defmodule Smalt.AWS.SigV4 do
  @moduledoc """
  AWS Signature V4 helper (AS1): `sign/1` produces an Authorization header,
  `verify/3` re-signs a `Plug.Conn` and compares in constant time.
  Pure; S3 mode (`service: "s3"`) does not double-encode the path.
  Creds lookup: `%{access_key_id => secret}` map or 1-arity fun.
  """
  import Bitwise

  @alg "AWS4-HMAC-SHA256"

  def sha256_hex(data), do: :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)
  defp hmac(k, d), do: :crypto.mac(:hmac, :sha256, k, d)

  def uri_encode(s, encode_slash? \\ true) do
    for <<c <- s>>, into: "" do
      cond do
        c in ?A..?Z or c in ?a..?z or c in ?0..?9 or c in [?-, ?_, ?., ?~] -> <<c>>
        c == ?/ and not encode_slash? -> "/"
        true -> "%" <> Base.encode16(<<c>>)
      end
    end
  end

  def canonical_query(qs) when is_binary(qs) do
    qs
    |> String.split("&", trim: true)
    |> Enum.map(fn kv ->
      {k, v} =
        case String.split(kv, "=", parts: 2) do
          [k, v] -> {k, v}
          [k] -> {k, ""}
        end

      {uri_encode(URI.decode(k |> String.replace("+", "%20"))),
       uri_encode(URI.decode(v |> String.replace("+", "%20")))}
    end)
    |> Enum.sort()
    |> Enum.map_join("&", fn {k, v} -> k <> "=" <> v end)
  end

  def signing_key(secret, date, region, service) do
    ("AWS4" <> secret) |> hmac(date) |> hmac(region) |> hmac(service) |> hmac("aws4_request")
  end

  @doc "Canonical request string. `headers` is a list of {lowercase_name, value}."
  def canonical_request(method, path, query, headers, signed, payload_hash, service) do
    path = if service == "s3", do: encode_path(path), else: path |> encode_path() |> uri_encode(false)

    ch =
      Enum.map_join(signed, "", fn n ->
        v = headers |> Enum.filter(fn {k, _} -> k == n end) |> Enum.map_join(",", fn {_, v} -> collapse(v) end)
        n <> ":" <> v <> "\n"
      end)

    Enum.join([method, path, canonical_query(query), ch, Enum.join(signed, ";"), payload_hash], "\n")
  end

  defp encode_path(""), do: "/"
  defp encode_path(p), do: p |> String.split("/") |> Enum.map_join("/", &uri_encode(URI.decode(&1)))
  defp collapse(v), do: v |> String.trim() |> String.replace(~r/\s+/, " ")

  def string_to_sign(amz_date, scope, canonical) do
    Enum.join([@alg, amz_date, scope, sha256_hex(canonical)], "\n")
  end

  @doc """
  Sign. opts: method, path (raw), query, headers (list, incl. host), body,
  access_key_id, secret, region, service, amz_date ("20260101T000000Z").
  Returns the Authorization header value.
  """
  def sign(o) do
    headers = Enum.map(o.headers, fn {k, v} -> {String.downcase(k), v} end)
    signed = headers |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> Enum.sort()
    ph = Map.get(o, :payload_hash) || sha256_hex(Map.get(o, :body) || "")
    date = binary_part(o.amz_date, 0, 8)
    scope = "#{date}/#{o.region}/#{o.service}/aws4_request"
    cr = canonical_request(o.method, o.path, Map.get(o, :query, ""), headers, signed, ph, o.service)
    sig = signing_key(o.secret, date, o.region, o.service) |> hmac(string_to_sign(o.amz_date, scope, cr)) |> Base.encode16(case: :lower)
    "#{@alg} Credential=#{o.access_key_id}/#{scope}, SignedHeaders=#{Enum.join(signed, ";")}, Signature=#{sig}"
  end

  def parse_auth("AWS4-HMAC-SHA256 " <> rest) do
    pairs = rest |> String.split(",") |> Enum.map(fn p -> p |> String.trim() |> String.split("=", parts: 2) end)

    with true <- Enum.all?(pairs, &match?([_, _], &1)),
         kv = Map.new(pairs, fn [k, v] -> {k, v} end),
         %{"Credential" => cred, "SignedHeaders" => sh, "Signature" => sig} <- kv,
         [akid, date, region, service, "aws4_request"] <- String.split(cred, "/") do
      {:ok, %{akid: akid, date: date, region: region, service: service, signed: String.split(sh, ";"), signature: sig}}
    else
      _ -> {:error, :malformed}
    end
  end

  def parse_auth(_), do: {:error, :malformed}

  @max_skew 900

  @doc """
  Default local credentials map: `%{"AKIDLOCAL" => "secretLocal"}` only when
  `config :smalt, :allow_default_aws_creds, true` (set in dev/test config);
  otherwise `%{}` so every key is refused. An explicit `:aws_creds` env wins.
  """
  def default_creds do
    case Application.get_env(:smalt, :aws_creds) do
      nil ->
        if Application.get_env(:smalt, :allow_default_aws_creds, false),
          do: %{"AKIDLOCAL" => "secretLocal"},
          else: %{}

      creds ->
        creds
    end
  end

  @doc """
  Parse an `x-amz-date` basic-ISO8601 value ("20260101T000000Z") to unix seconds.

      iex> Smalt.AWS.SigV4.parse_amz_date("20260101T000000Z")
      {:ok, 1767225600}
      iex> Smalt.AWS.SigV4.parse_amz_date("nope")
      :error
  """
  def parse_amz_date(<<y::binary-4, mo::binary-2, d::binary-2, ?T, h::binary-2, mi::binary-2, s::binary-2, ?Z>>) do
    with {:ok, date} <- Date.from_iso8601("#{y}-#{mo}-#{d}"),
         {:ok, time} <- Time.from_iso8601("#{h}:#{mi}:#{s}"),
         {:ok, dt} <- DateTime.new(date, time, "Etc/UTC") do
      {:ok, DateTime.to_unix(dt)}
    else
      _ -> :error
    end
  end

  def parse_amz_date(_), do: :error

  defp check_headers(p, amz_date, opts) do
    now = Keyword.get_lazy(opts, :now, fn -> System.system_time(:second) end)
    skew = Keyword.get(opts, :max_skew, Application.get_env(:smalt, :sigv4_max_skew, @max_skew))

    with true <- "host" in p.signed and "x-amz-date" in p.signed,
         true <- byte_size(p.date) == 8 and String.starts_with?(amz_date, p.date),
         {:ok, t} <- parse_amz_date(amz_date),
         true <- skew == :infinity or abs(now - t) <= skew do
      :ok
    else
      _ -> {:error, :mismatch}
    end
  end

  @doc """
  Verify a conn. Returns {:ok, akid} | {:error, :missing|:malformed|:unknown_key|:mismatch}.
  opts: `now:` unix seconds (default system time), `max_skew:` seconds (default 900,
  app env `:sigv4_max_skew`). A present `x-amz-content-sha256` other than
  UNSIGNED-PAYLOAD / STREAMING-* must equal sha256(body) else `:mismatch`.
  """
  def verify(conn, body, creds, opts \\ []) do
    with [auth] <- Plug.Conn.get_req_header(conn, "authorization"),
         {:ok, p} <- parse_auth(auth),
         {:ok, secret} <- lookup(creds, p.akid),
         [amz_date] <- Plug.Conn.get_req_header(conn, "x-amz-date"),
         :ok <- check_headers(p, amz_date, opts),
         {:ok, ph} <- payload_hash_header(conn, body) do
      hdrs = for {k, v} <- conn.req_headers, do: {String.downcase(k), v}
      body = body || ""
      body_ok = ph == "UNSIGNED-PAYLOAD" or String.starts_with?(ph, "STREAMING-") or const_eq(ph, sha256_hex(body))
      scope = "#{p.date}/#{p.region}/#{p.service}/aws4_request"
      cr = canonical_request(conn.method, conn.request_path, conn.query_string, hdrs, p.signed, ph, p.service)
      expected = signing_key(secret, p.date, p.region, p.service) |> hmac(string_to_sign(amz_date, scope, cr)) |> Base.encode16(case: :lower)
      if body_ok and const_eq(expected, p.signature), do: {:ok, p.akid}, else: {:error, :mismatch}
    else
      [] -> {:error, :missing}
      {:error, _} = e -> e
      :error -> {:error, :unknown_key}
      _ -> {:error, :malformed}
    end
  end

  defp payload_hash_header(conn, body) do
    case Plug.Conn.get_req_header(conn, "x-amz-content-sha256") do
      [] -> {:ok, sha256_hex(body || "")}
      [h] -> {:ok, h}
      _ -> {:error, :malformed}
    end
  end

  defp lookup(m, k) when is_map(m), do: Map.fetch(m, k)
  defp lookup(f, k) when is_function(f, 1), do: f.(k)

  defp const_eq(a, b) when byte_size(a) == byte_size(b) do
    a |> :binary.bin_to_list() |> Enum.zip(:binary.bin_to_list(b)) |> Enum.reduce(0, fn {x, y}, acc -> acc ||| bxor(x, y) end) == 0
  end

  defp const_eq(_, _), do: false
end
