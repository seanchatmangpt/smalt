defmodule Smalt.Raid.WireHttpBackend do
  @moduledoc """
  `Smalt.Raid.L14StripeBackend` that stores each cloud's shard on a real HTTP
  endpoint, one endpoint per cloud (`:aws`, `:azure`, `:gcp`, `:oci`), over real
  sockets (`Smalt.Raid.WireHttp`) with cloud-shaped signing (`Smalt.Raid.WireAuth`).

  ## Selection and precedence

  Selected by `SMALT_RAID_BACKEND=wire_http_4cloud` (see
  `Smalt.Raid.SovereignRaid`). Precedence when that env var is set:

    1. the env var outranks the `:smalt, :raid_root` application env (ignored);
    2. an explicit `:backend` other than this module, or any `:root` opt, is
       REFUSED (`{:refused, 0xE501, _}`), so the in-memory L14 map and file roots
       can never silently stand in for the wire backend;
    3. `:backend_opts` configure this module.

  When the env var is unset/empty the legacy rules apply unchanged (`:backend`, then
  `:root`, then app env). Any other value is refused (`0xE501`).

  ## Configuration (fail closed)

  Per cloud, opts `endpoints: %{aws: %{url:, access_key:, secret:, region:}, ...}`
  override env `SMALT_RAID_<CLOUD>_ENDPOINT`, `SMALT_RAID_<CLOUD>_ACCESS_KEY`,
  `SMALT_RAID_<CLOUD>_SECRET_KEY` (`<CLOUD>` = `AWS|AZURE|GCP|OCI`). `init/1` returns
  `{:error, {:refused, 0xE502, {:missing_credentials, cloud}}}` (or
  `{:missing_endpoint, cloud}`) when any of the four lacks a value; it never
  degrades to fewer clouds.

  Optional `SMALT_RAID_<CLOUD>_REGION` (or endpoint `:region`) sets the signing region.

  Other opts: `:bucket` (default `"smalt-raid"`), `:timeout` (ms, default 5000),
  `:meta_quorum` (clouds that must ack a metadata write, default 2), `:skip` (clouds
  never contacted by meta put/get/delete), `:down` (known-down clouds that get the
  shorter `:down_timeout`, default 250 ms). A meta quorum failure returns
  `{:error, {:partition_refused, 0xE50A}}` and deletes the key's objects unless the
  key already had metadata. `get_meta/2` reads all active clouds: majority wins,
  candidates are ordered by `{:version, count}` (highest version, then majority).

  Objects: `/<bucket>/raid/<url-encoded key>/<cloud>.shard` and `.../meta` (the
  metadata term is replicated to all four clouds). `list_keys/1` reflects keys
  written/deleted through this state value only (S3-style listing is not modelled).
  `get_shard/3` maps any failure (blackout, 404, auth) to `:error`.
  """

  @behaviour Smalt.Raid.L14StripeBackend

  alias Smalt.Raid.{WireAuth, WireHttp}

  @clouds [:aws, :azure, :gcp, :oci]
  @selector "wire_http_4cloud"
  @deadline_slack_ms 500
  @deadline_cap_ms 20_000
  @max_meta_bytes 1_048_576

  @doc "Env var name that selects this backend."
  @spec selector_env() :: String.t()
  def selector_env, do: "SMALT_RAID_BACKEND"

  @doc "Selector value for this backend."
  @spec selector_value() :: String.t()
  def selector_value, do: @selector

  @doc "Object path for `key`/`name` inside `bucket` (what is signed and stored)."
  @spec object_path(String.t(), String.t(), String.t()) :: String.t()
  def object_path(bucket, key, name),
    do: "/" <> bucket <> "/raid/" <> URI.encode(key, &URI.char_unreserved?/1) <> "/" <> name

  @impl true
  @spec init(keyword()) :: {:ok, map()} | {:error, {:refused, 0xE502, term()}}
  def init(opts) do
    with {:ok, endpoints} <- resolve_endpoints(opts) do
      {:ok,
       %{
         endpoints: endpoints,
         bucket: Keyword.get(opts, :bucket, "smalt-raid"),
         timeout: Keyword.get(opts, :timeout, 5_000),
         meta_quorum: Keyword.get(opts, :meta_quorum, 2),
         skip: Keyword.get(opts, :skip, []),
         down: Keyword.get(opts, :down, []),
         down_timeout: Keyword.get(opts, :down_timeout, 250),
         keys: MapSet.new()
       }}
    end
  end

  @impl true
  def put_shard(st, key, cloud, bin) do
    [{^cloud, res}] = fan_out(st, [cloud], &call(st, &1, "PUT", object_path(st.bucket, key, "#{&1}.shard"), bin))

    case res do
      {:ok, %{status: s}} when s in [200, 201, 204] -> {:ok, st}
      {:ok, %{status: s}} -> {:error, {:http, s}}
      {:error, _} = err -> err
    end
  end

  @impl true
  def get_shard(st, key, cloud) do
    case call(st, cloud, "GET", object_path(st.bucket, key, "#{cloud}.shard"), <<>>) do
      {:ok, %{status: 200, body: body}} -> {:ok, body}
      _ -> :error
    end
  end

  @impl true
  def put_meta(st, key, meta), do: put_meta(st, key, meta, [])

  @doc """
  `put_meta/3` with options. `existed?: boolean` states whether the key already had
  metadata (callers that already read it avoid a second 4-cloud `get_meta/2`);
  when absent it is computed.
  """
  @spec put_meta(map(), String.t(), term(), keyword()) :: {:ok, map()} | {:error, term()}
  def put_meta(st, key, meta, opts) do
    bin = :erlang.term_to_binary(meta)
    path = object_path(st.bucket, key, "meta")

    acks =
      st
      |> fan_out(active(st), &call(st, &1, "PUT", path, bin))
      |> Enum.count(fn {_cloud, res} -> match?({:ok, %{status: s}} when s in [200, 201, 204], res) end)

    if acks >= st.meta_quorum do
      {:ok, %{st | keys: MapSet.put(st.keys, key)}}
    else
      # Quorum failure: roll back this key's shards unless it already existed.
      existed? =
        case Keyword.fetch(opts, :existed?) do
          {:ok, v} when is_boolean(v) -> v
          _ -> match?({:ok, _}, get_meta(st, key))
        end

      # Best-effort rollback; the quorum refusal is the typed result either way.
      unless existed?, do: _ = delete_key(st, key)
      {:error, {:partition_refused, 0xE50A}}
    end
  end

  # Reads meta from every active cloud; majority wins, ties broken by highest
  # `:version` (absent = 0).
  @impl true
  def get_meta(st, key) do
    path = object_path(st.bucket, key, "meta")

    metas =
      for cloud <- active(st),
          {:ok, %{status: 200, body: body}} <- [call(st, cloud, "GET", path, <<>>)],
          {:ok, meta} <- [safe_term(body)],
          do: meta

    case metas do
      [] ->
        :error

      _ ->
        best =
          metas
          |> Enum.frequencies()
          |> Enum.max_by(fn {m, n} -> {meta_version(m), n} end)
          |> elem(0)

        {:ok, best}
    end
  end

  @impl true
  def delete_key(st, key), do: delete_key(st, key, [])

  @doc """
  `delete_key/2` with options. `clouds: [atom]` restricts deletion to those clouds
  (intersected with the active set); default is every active cloud. Every cloud's
  shard and meta DELETE is checked; any non-2xx/timeout yields
  `{:error, {:partial_delete, failed_clouds}}` (sorted, unique) and the key stays listed.
  """
  @spec delete_key(map(), String.t(), keyword()) :: {:ok, map()} | {:error, {:partial_delete, [atom()]}}
  def delete_key(st, key, opts) do
    clouds =
      case Keyword.fetch(opts, :clouds) do
        {:ok, list} when is_list(list) -> Enum.filter(active(st), &(&1 in list))
        _ -> active(st)
      end

    failed =
      clouds
      |> Enum.flat_map(&[{&1, "#{&1}.shard"}, {&1, "meta"}])
      |> then(&fan_out(st, &1, fn {cloud, name} -> call(st, cloud, "DELETE", object_path(st.bucket, key, name), <<>>) end))
      |> Enum.reject(fn {_item, res} -> match?({:ok, %{status: s}} when s in [200, 202, 204, 404], res) end)
      |> Enum.map(fn {{cloud, _name}, _res} -> cloud end)
      |> Enum.uniq()
      |> Enum.sort()

    case failed do
      [] -> {:ok, %{st | keys: MapSet.delete(st.keys, key)}}
      _ -> {:error, {:partial_delete, failed}}
    end
  end

  @impl true
  def list_keys(st), do: MapSet.to_list(st.keys)

  # --- internals ---

  defp active(st), do: @clouds -- st.skip

  # Runs `fun` over `items` concurrently (<= 8 at once) under one per-op deadline
  # (largest per-cloud timeout + slack, capped well below the 30s call timeout).
  # A task past its deadline is killed and yields `{:error, :op_deadline}`; a crash
  # yields `{:error, {:exit, reason}}`. Returns `[{item, result}]` in input order.
  # `items` are clouds or `{cloud, name}` tuples.
  @spec fan_out(map(), [term()], (term() -> term())) :: [{term(), term()}]
  defp fan_out(_st, [], _fun), do: []

  defp fan_out(st, items, fun) do
    deadline =
      items
      |> Enum.map(fn
        {cloud, _name} -> timeout_for(st, cloud)
        cloud -> timeout_for(st, cloud)
      end)
      |> Enum.max()
      |> Kernel.+(@deadline_slack_ms)
      |> min(@deadline_cap_ms)

    items
    |> Task.async_stream(fun, max_concurrency: 8, timeout: deadline, on_timeout: :kill_task, ordered: true)
    |> Enum.zip(items)
    |> Enum.map(fn
      {{:ok, res}, item} -> {item, res}
      {{:exit, :timeout}, item} -> {item, {:error, :op_deadline}}
      {{:exit, reason}, item} -> {item, {:error, {:exit, reason}}}
    end)
  end

  defp meta_version(%{version: v}) when is_integer(v), do: v
  defp meta_version(_), do: 0

  defp timeout_for(st, cloud),
    do: if(cloud in st.down, do: min(st.timeout, st.down_timeout), else: st.timeout)

  # Remote bodies are untrusted: cap size before decoding, and decode with :safe
  # (no new atoms, no funs).
  defp safe_term(bin) when is_binary(bin) and byte_size(bin) <= @max_meta_bytes do
    {:ok, :erlang.binary_to_term(bin, [:safe])}
  rescue
    ArgumentError -> :error
  end

  defp safe_term(_), do: :error

  defp call(st, cloud, method, path, body) do
    ep = Map.fetch!(st.endpoints, cloud)

    req = %{
      method: method,
      host: WireHttp.authority(ep.url),
      path: path,
      content_sha256: WireAuth.sha256_hex(body),
      content_length: byte_size(body),
      date: WireAuth.stamp()
    }

    headers = WireAuth.sign(cloud, ep, req) ++ [{"content-type", "application/octet-stream"}]
    WireHttp.request(method, ep.url <> path, headers, body, timeout: timeout_for(st, cloud))
  end

  defp resolve_endpoints(opts) do
    given = opts |> Keyword.get(:endpoints, %{}) |> Map.new()

    Enum.reduce_while(@clouds, {:ok, %{}}, fn cloud, {:ok, acc} ->
      cfg = given |> Map.get(cloud, %{}) |> Map.new()
      up = cloud |> Atom.to_string() |> String.upcase()
      pick = fn key, suffix -> present(Map.get(cfg, key)) || present(System.get_env("SMALT_RAID_#{up}_#{suffix}")) end

      ak = pick.(:access_key, "ACCESS_KEY")
      sk = pick.(:secret, "SECRET_KEY")
      url = pick.(:url, "ENDPOINT")

      cond do
        is_nil(ak) or is_nil(sk) ->
          {:halt, {:error, {:refused, 0xE502, {:missing_credentials, cloud}}}}

        is_nil(url) ->
          {:halt, {:error, {:refused, 0xE502, {:missing_endpoint, cloud}}}}

        true ->
          ep = %{
            url: String.trim_trailing(url, "/"),
            access_key: ak,
            secret: sk,
            region: present(Map.get(cfg, :region)) || present(System.get_env("SMALT_RAID_#{up}_REGION"))
          }

          {:cont, {:ok, Map.put(acc, cloud, ep)}}
      end
    end)
  end

  defp present(v) when is_binary(v) and v != "", do: v
  defp present(_), do: nil
end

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

defmodule Smalt.Raid.WireHttp do
  @moduledoc """
  Minimal HTTP/1.1 client over real OTP sockets (`:gen_tcp`, or `:ssl` for `https`),
  one request per connection (`connection: close`). No dependencies beyond OTP.
  """

  @default_max_bytes 64 * 1024 * 1024

  @type response :: %{status: non_neg_integer(), headers: %{String.t() => String.t()}, body: binary()}

  @doc "`host:port` authority string for `url` (used as the signed Host header)."
  @spec authority(String.t()) :: String.t()
  def authority(url) do
    u = URI.parse(url)
    "#{u.host}:#{u.port}"
  end

  @doc """
  Performs one request. `headers` are `{name, value}` pairs; Host, Content-Length and
  Connection are added. Options: `:timeout` (ms, total deadline, default 5000);
  `:max_bytes` (cap on total received bytes, default 64 MiB; exceeded ->
  `{:error, :body_too_large}`). `Transfer-Encoding: chunked` responses are refused with
  `{:error, :chunked_unsupported}`.
  """
  @spec request(String.t(), String.t(), [{String.t(), String.t()}], binary(), keyword()) ::
          {:ok, response()} | {:error, term()}
  def request(method, url, headers, body, opts \\ []) do
    opts = if is_list(opts), do: opts, else: []
    timeout = Keyword.get(opts, :timeout, 5_000)
    max_bytes = Keyword.get(opts, :max_bytes, @default_max_bytes)
    deadline = System.monotonic_time(:millisecond) + timeout
    u = URI.parse(url)
    path = u.path || "/"
    mod = if u.scheme == "https", do: :ssl, else: :gen_tcp

    copts =
      [:binary, active: false, packet: :raw, nodelay: true] ++
        if u.scheme == "https",
          do:
            [
              verify: :verify_peer,
              cacerts: :public_key.cacerts_get(),
              server_name_indication: String.to_charlist(u.host)
            ]
            |> Smalt.TLS.enforce_cnsa2_groups(Keyword.get(opts, :crypto_profile)),
          else: []

    head =
      [
        "#{method} #{path} HTTP/1.1\r\n",
        "host: #{u.host}:#{u.port}\r\n",
        "content-length: #{byte_size(body)}\r\n",
        "connection: close\r\n"
        | Enum.map(headers, fn {k, v} -> [k, ": ", v, "\r\n"] end)
      ] ++ ["\r\n"]

    case mod.connect(String.to_charlist(u.host), u.port, copts, timeout) do
      {:ok, sock} ->
        try do
          with :ok <- mod.send(sock, [head, body]),
               {:ok, raw} <- recv_all(mod, sock, <<>>, deadline, max_bytes) do
            parse_response(raw)
          end
        after
          mod.close(sock)
        end

      {:error, reason} ->
        {:error, {:connect, reason}}
    end
  end

  defp recv_all(mod, sock, acc, deadline, max_bytes) do
    remaining = deadline - System.monotonic_time(:millisecond)

    if remaining <= 0 do
      {:error, :timeout}
    else
      case mod.recv(sock, 0, remaining) do
        {:ok, data} when byte_size(acc) + byte_size(data) > max_bytes ->
          {:error, :body_too_large}

        {:ok, data} ->
          recv_all(mod, sock, acc <> data, deadline, max_bytes)

        {:error, :closed} when acc != <<>> ->
          {:ok, acc}

        {:error, :closed} ->
          {:error, :empty_response}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  @doc false
  @spec parse_response(binary()) :: {:ok, response()} | {:error, term()}
  def parse_response(raw) do
    with [head, body] <- :binary.split(raw, "\r\n\r\n"),
         [status_line | header_lines] <- :binary.split(head, "\r\n", [:global]),
         {:ok, status} <- parse_status(status_line) do
      headers =
        for line <- header_lines,
            [k, v] <- [:binary.split(line, ":")],
            into: %{},
            do: {ascii_downcase(k), trim_ows(v)}

      cond do
        chunked?(headers) ->
          {:error, :chunked_unsupported}

        true ->
          case Map.get(headers, "content-length") do
            nil ->
              {:ok, %{status: status, headers: headers, body: body}}

            cl ->
              case Integer.parse(cl) do
                {n, _} when n >= 0 and byte_size(body) >= n ->
                  {:ok, %{status: status, headers: headers, body: binary_part(body, 0, n)}}

                _ ->
                  {:error, :truncated_body}
              end
          end
      end
    else
      _ -> {:error, :malformed_response}
    end
  end

  defp parse_status(<<"HTTP/1.", v, " ", a, b, c, rest::binary>>)
       when v in ?0..?9 and a in ?0..?9 and b in ?0..?9 and c in ?0..?9 and
              (rest == "" or binary_part(rest, 0, 1) == " ") do
    {:ok, (a - ?0) * 100 + (b - ?0) * 10 + (c - ?0)}
  end

  defp parse_status(_), do: :error

  defp chunked?(headers) do
    case Map.get(headers, "transfer-encoding") do
      nil -> false
      te -> :binary.match(ascii_downcase(te), "chunked") != :nomatch
    end
  end

  defp ascii_downcase(bin), do: for(<<c <- bin>>, into: <<>>, do: <<lower(c)>>)

  defp lower(c) when c in ?A..?Z, do: c + 32
  defp lower(c), do: c

  defp trim_ows(<<c, rest::binary>>) when c in [?\s, ?\t], do: trim_ows(rest)
  defp trim_ows(bin), do: trim_tail(bin, byte_size(bin))

  defp trim_tail(_bin, 0), do: <<>>

  defp trim_tail(bin, n) do
    case :binary.at(bin, n - 1) do
      c when c in [?\s, ?\t, ?\r] -> trim_tail(bin, n - 1)
      _ -> binary_part(bin, 0, n)
    end
  end
end
