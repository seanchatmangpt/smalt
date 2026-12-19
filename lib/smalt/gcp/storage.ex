defmodule Smalt.GCP.Storage do
  @moduledoc """
  Google Cloud Storage dialect core (GS1): pure functions over an immutable
  state map. No process, no I/O. `Smalt.GCP.Storage.Server` owns the state;
  `Smalt.GCP.Storage.Router` is the wire face.

  Errors are typed: `{:error, %{status: int, reason: String.t(), message: String.t()}}`
  with GCS reason vocabulary (`notFound`, `conflict`, `conditionNotMet`, `invalid`).
  """

  require Logger

  @type state :: %{
          gen: non_neg_integer(),
          buckets: map(),
          objects: map(),
          uploads: map()
        }

  def new, do: %{gen: 0, buckets: %{}, objects: %{}, uploads: %{}}

  def err(status, reason, message), do: {:error, %{status: status, reason: reason, message: message}}

  # ---- buckets -----------------------------------------------------------

  def create_bucket(st, name, opts \\ %{}) do
    cond do
      not valid_bucket?(name) -> err(400, "invalid", "Invalid bucket name: #{inspect(name)}")
      Map.has_key?(st.buckets, name) -> err(409, "conflict", "You already own this bucket. Please select another name.")
      true ->
        {st, g} = bump(st)
        b = %{"kind" => "storage#bucket", "id" => name, "name" => name,
              "location" => Map.get(opts, "location", "US"),
              "storageClass" => Map.get(opts, "storageClass", "STANDARD"),
              "timeCreated" => now_iso(), "metageneration" => "1",
              "etag" => "CAE=", "generation_seed" => g}
        {:ok, put_in(st.buckets[name], Map.delete(b, "generation_seed")), Map.delete(b, "generation_seed")}
    end
  end

  def get_bucket(st, name) do
    case st.buckets do
      %{^name => b} -> {:ok, b}
      _ -> err(404, "notFound", "The specified bucket does not exist.")
    end
  end

  def list_buckets(st), do: {:ok, st.buckets |> Map.values() |> Enum.sort_by(& &1["name"])}

  def delete_bucket(st, name) do
    with {:ok, _} <- get_bucket(st, name) do
      if Enum.any?(st.objects, fn {{b, _}, _} -> b == name end) do
        err(409, "conflict", "The bucket you tried to delete was not empty.")
      else
        {:ok, %{st | buckets: Map.delete(st.buckets, name)}}
      end
    end
  end

  def valid_bucket?(n) when is_binary(n), do: Regex.match?(~r/^[a-z0-9][a-z0-9._-]{1,220}[a-z0-9]$/, n)
  def valid_bucket?(_), do: false

  # ---- objects -----------------------------------------------------------

  @doc "Insert an object. `pre` is a map of precondition query params (binary keys)."
  def put_object(st, bucket, name, data, meta \\ %{}, pre \\ %{}) when is_binary(data) do
    with {:ok, _} <- get_bucket(st, bucket),
         :ok <- valid_name(name),
         cur = st.objects[{bucket, name}],
         :ok <- check_worm(cur, pre["now"]),
         :ok <- check_pre(cur, pre),
         {:ok, next_retention} <- resolve_retention(cur, meta) do
      {st, g} = bump(st)
      cur_temp = (cur && Map.get(cur, :temporary_hold, false)) || false
      cur_event = (cur && Map.get(cur, :event_based_hold, false)) || false

      obj = %{
        bucket: bucket, name: name, data: data, generation: g,
        metageneration: 1,
        content_type: Map.get(meta, "contentType", "application/octet-stream"),
        metadata: Map.get(meta, "metadata", %{}),
        md5: Base.encode64(:crypto.hash(:md5, data)),
        crc32c: Base.encode64(<<:erlang.crc32(data)::32>>),
        temporary_hold: cur_temp or Map.get(meta, "temporaryHold") == true,
        event_based_hold: cur_event or Map.get(meta, "eventBasedHold") == true,
        retention_expiration: next_retention,
        updated: now_iso()
      }
      {:ok, put_in(st.objects[{bucket, name}], obj), obj}
    end
  end

  @hold_keys [:temporary_hold, :event_based_hold]

  def set_object_hold(st, bucket, name, opts) when is_map(opts) do
    with :ok <- validate_hold_keys(opts),
         {:ok, obj} <- get_object(st, bucket, name),
         {:ok, next_temp} <- resolve_hold_flag(opts, :temporary_hold, Map.get(obj, :temporary_hold, false)),
         {:ok, next_event} <- resolve_hold_flag(opts, :event_based_hold, Map.get(obj, :event_based_hold, false)) do
      obj2 =
        obj
        |> Map.put(:temporary_hold, next_temp)
        |> Map.put(:event_based_hold, next_event)

      {:ok, put_in(st.objects[{bucket, name}], obj2), obj2}
    end
  end

  def set_object_hold(_st, _bucket, _name, _opts) do
    err(400, "invalid", "Hold options must be a map.")
  end

  defp validate_hold_keys(opts) do
    case Map.keys(opts) -- @hold_keys do
      [] -> :ok
      unknown -> err(400, "invalid", "Unknown hold option key(s): #{inspect(unknown)}.")
    end
  end

  defp resolve_hold_flag(opts, key, default) do
    case Map.fetch(opts, key) do
      :error -> {:ok, default}
      {:ok, v} when is_boolean(v) -> {:ok, v}
      {:ok, _} -> err(400, "invalid", "Invalid #{key}: must be a boolean.")
    end
  end

  def set_object_retention(st, bucket, name, retention_iso) do
    with {:ok, obj} <- get_object(st, bucket, name),
         :ok <- validate_retention_update(Map.get(obj, :retention_expiration), retention_iso) do
      obj2 = Map.put(obj, :retention_expiration, retention_iso)
      {:ok, put_in(st.objects[{bucket, name}], obj2), obj2}
    end
  end

  defp resolve_retention(cur, meta) do
    cur_ret = cur && Map.get(cur, :retention_expiration)

    if Map.has_key?(meta, "retentionExpirationTime") do
      new_ret = Map.get(meta, "retentionExpirationTime")

      with :ok <- validate_retention_update(cur_ret, new_ret) do
        {:ok, new_ret}
      end
    else
      {:ok, cur_ret}
    end
  end

  defp validate_retention_update(nil, nil), do: :ok

  defp validate_retention_update(_cur_iso, nil) do
    err(403, "forbidden", "Cannot clear an existing retentionExpirationTime.")
  end

  defp validate_retention_update(cur_iso, new_iso) do
    with {:ok, new_dt} <- parse_iso8601(new_iso) do
      if is_nil(cur_iso) do
        :ok
      else
        case parse_iso8601(cur_iso) do
          {:ok, cur_dt} ->
            if DateTime.compare(new_dt, cur_dt) == :lt do
              err(403, "forbidden", "Cannot shorten existing retentionExpirationTime from #{cur_iso} to #{new_iso}.")
            else
              :ok
            end

          :error ->
            err(403, "forbidden", "Object has invalid retentionExpirationTime and cannot be modified.")
        end
      end
    else
      :error ->
        err(403, "forbidden", "Invalid retentionExpirationTime: must be a valid ISO8601 timestamp.")
    end
  end

  defp parse_iso8601(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, dt, _} -> {:ok, dt}
      _ -> :error
    end
  end

  defp parse_iso8601(_), do: :error

  defp parse_now(nil), do: {:ok, DateTime.utc_now()}
  defp parse_now(%DateTime{} = dt), do: {:ok, dt}
  defp parse_now(iso) when is_binary(iso), do: parse_iso8601(iso)
  defp parse_now(_), do: :error

  defp check_worm(nil, _now_opt), do: :ok

  defp check_worm(obj, now_opt) do
    retention = Map.get(obj, :retention_expiration)

    cond do
      Map.get(obj, :temporary_hold, false) == true ->
        err(403, "forbidden", "Object is under temporaryHold and cannot be modified or deleted.")

      Map.get(obj, :event_based_hold, false) == true ->
        err(403, "forbidden", "Object is under eventBasedHold and cannot be modified or deleted.")

      not is_nil(retention) ->
        with {:ok, ret_dt} <- parse_iso8601(retention),
             {:ok, now_dt} <- parse_now(now_opt) do
          if DateTime.compare(ret_dt, now_dt) == :gt do
            err(403, "forbidden", "Object is under retention policy until #{retention}.")
          else
            :ok
          end
        else
          :error ->
            err(403, "forbidden", "Object has invalid retentionExpirationTime or clock value and cannot be modified or deleted.")
        end

      true ->
        :ok
    end
  end

  def get_object(st, bucket, name, pre \\ %{}) do
    with {:ok, _} <- get_bucket(st, bucket) do
      case st.objects[{bucket, name}] do
        nil -> err(404, "notFound", "No such object: #{bucket}/#{name}")
        obj ->
          with :ok <- check_pre(obj, pre), do: {:ok, obj}
      end
    end
  end

  def delete_object(st, bucket, name, pre \\ %{}) do
    with {:ok, _} <- get_bucket(st, bucket),
         {:ok, obj} <- get_object(st, bucket, name, pre),
         :ok <- check_worm(obj, pre["now"]) do
      {:ok, %{st | objects: Map.delete(st.objects, {bucket, name})}}
    end
  end

  @doc "List objects with prefix/delimiter. Returns {:ok, %{items, prefixes}}."
  def list_objects(st, bucket, opts \\ %{}) do
    with {:ok, _} <- get_bucket(st, bucket) do
      prefix = Map.get(opts, "prefix", "")
      delim = Map.get(opts, "delimiter")

      names =
        st.objects
        |> Enum.filter(fn {{b, n}, _} -> b == bucket and String.starts_with?(n, prefix) end)
        |> Enum.sort_by(fn {{_, n}, _} -> n end)

      {items, prefixes} =
        Enum.reduce(names, {[], MapSet.new()}, fn {{_, n}, o}, {i, p} ->
          rest = String.replace_prefix(n, prefix, "")
          case delim not in [nil, ""] and :binary.match(rest, delim) do
            {pos, len} -> {i, MapSet.put(p, prefix <> binary_part(rest, 0, pos + len))}
            _ -> {[o | i], p}
          end
        end)

      {:ok, %{items: Enum.reverse(items), prefixes: prefixes |> MapSet.to_list() |> Enum.sort()}}
    end
  end

  @doc "Compose up to 32 source objects (by name, optional generation) into destination."
  def compose(st, bucket, dest, sources, meta \\ %{}, pre \\ %{}) do
    cond do
      not is_list(sources) -> err(400, "invalid", "Sources must be a list.")
      sources == [] -> err(400, "invalid", "You must provide at least one source component.")
      length(sources) > 32 -> err(400, "invalid", "The number of source components provided (#{length(sources)}) exceeds the maximum (32)")
      true ->
        with {:ok, _} <- get_bucket(st, bucket),
             :ok <- valid_name(dest),
             :ok <- check_worm(st.objects[{bucket, dest}], pre["now"]) do
          sources
          |> Enum.reduce_while({:ok, []}, fn
            s, {:ok, acc} when is_map(s) ->
              name = s["name"]
              spre = if s["generation"], do: %{"ifGenerationMatch" => to_string(s["generation"])}, else: %{}
              case get_object(st, bucket, name, spre) do
                {:ok, o} -> {:cont, {:ok, [o.data | acc]}}
                e -> {:halt, e}
              end

            _s, _acc ->
              {:halt, err(400, "invalid", "Each source component must be a map with a \"name\" key.")}
          end)
          |> case do
            {:ok, parts} -> put_object(st, bucket, dest, parts |> Enum.reverse() |> IO.iodata_to_binary(), meta, pre)
            e -> e
          end
        end
    end
  end

  def valid_name(n) when is_binary(n) and byte_size(n) in 1..1024, do: :ok
  def valid_name(_), do: err(400, "invalid", "Invalid object name")

  # ---- preconditions -----------------------------------------------------

  def check_pre(cur, pre) do
    gen = if cur, do: cur.generation, else: 0
    meta = if cur, do: cur.metageneration, else: 0

    checks = [
      {"ifGenerationMatch", &(&1 == gen)},
      {"ifGenerationNotMatch", &(&1 != gen)},
      {"ifMetagenerationMatch", &(&1 == meta)},
      {"ifMetagenerationNotMatch", &(&1 != meta)}
    ]

    Enum.find_value(checks, :ok, fn {k, f} ->
      case pre[k] do
        nil -> nil
        v ->
          case Integer.parse(to_string(v)) do
            {n, ""} -> if f.(n), do: nil, else: precondition_failed()
            _ -> err(400, "invalid", "Invalid #{k}")
          end
      end
    end)
  end

  defp precondition_failed, do: err(412, "conditionNotMet", "At least one of the pre-conditions you specified did not hold.")

  # ---- resumable uploads -------------------------------------------------

  def start_resumable(st, bucket, name, meta, pre) do
    with {:ok, _} <- get_bucket(st, bucket), :ok <- valid_name(name) do
      {st, g} = bump(st)
      id = "smalt-gcs-" <> Integer.to_string(g) <> "-" <> Base.url_encode64(:crypto.strong_rand_bytes(6), padding: false)
      up = %{bucket: bucket, name: name, meta: meta, pre: pre, buf: ""}
      {:ok, put_in(st.uploads[id], up), id}
    end
  end

  @doc """
  Apply a chunk to a resumable session. `range` is the parsed Content-Range:
  `{first, last, total}` with total `:unknown` or integer, or `{:status, total}`
  for a `bytes */N` query. Returns `{:incomplete, st, committed_size}` or
  `{:ok, st, obj}`.
  """
  def upload_chunk(st, id, chunk, range) do
    case st.uploads[id] do
      nil -> err(404, "notFound", "Upload session not found")
      up ->
        size = byte_size(up.buf)

        case range do
          {:status, _} -> {:incomplete, st, size}
          {first, _last, total} when first == size ->
            buf = up.buf <> chunk
            cond do
              is_integer(total) and byte_size(buf) == total -> finalize(st, id, %{up | buf: buf})
              is_integer(total) and byte_size(buf) > total -> err(400, "invalid", "Content-Range exceeds total")
              true -> {:incomplete, put_in(st.uploads[id], %{up | buf: buf}), byte_size(buf)}
            end
          {first, _, _} -> err(400, "invalid", "Expected offset #{size}, got #{first}")
        end
    end
  end

  defp finalize(st, id, up) do
    st = %{st | uploads: Map.delete(st.uploads, id)}
    put_object(st, up.bucket, up.name, up.buf, up.meta, up.pre)
  end

  def parse_content_range("bytes */" <> t), do: {:status, parse_total(t)}
  def parse_content_range("bytes " <> rest) do
    with [rng, t] <- String.split(rest, "/", parts: 2),
         [f, l] <- String.split(rng, "-", parts: 2),
         {f, ""} <- Integer.parse(f), {l, ""} <- Integer.parse(l) do
      {f, l, parse_total(t)}
    else
      _ -> :error
    end
  end
  def parse_content_range(_), do: :error
  defp parse_total("*"), do: :unknown
  defp parse_total(t), do: (case Integer.parse(t), do: ({n, ""} -> n; _ -> :unknown))

  # ---- signed URLs (V4-shaped, emulator key) -----------------------------

  @doc "Build V4-style signed URL query for `method` on `/bucket/object`."
  def sign_url(method, bucket, object, opts) do
    key = Keyword.fetch!(opts, :key)
    email = Keyword.get(opts, :email, "emulator@smalt.iam.gserviceaccount.com")
    expires = Keyword.get(opts, :expires, 3600)
    date = Keyword.get(opts, :date, DateTime.utc_now())
    stamp = Calendar.strftime(date, "%Y%m%dT%H%M%SZ")
    cred = "#{email}/#{Calendar.strftime(date, "%Y%m%d")}/auto/storage/goog4_request"

    q = [{"X-Goog-Algorithm", "GOOG4-HMAC-SHA256"}, {"X-Goog-Credential", cred},
         {"X-Goog-Date", stamp}, {"X-Goog-Expires", to_string(expires)}, {"X-Goog-SignedHeaders", "host"}]

    sig = sig(key, method, "/#{bucket}/#{object}", q)
    "/#{bucket}/#{object}?" <> URI.encode_query(q ++ [{"X-Goog-Signature", sig}], :rfc3986)
  end

  @doc "Verify a signed URL given method, path and decoded query map."
  def verify_signed(method, path, query, key, now \\ DateTime.utc_now()) do
    with %{"X-Goog-Signature" => given, "X-Goog-Date" => stamp, "X-Goog-Expires" => exp} <- query,
         {:ok, ndt} <- parse_stamp(stamp),
         {e, ""} <- Integer.parse(exp) do
      q = query |> Map.delete("X-Goog-Signature") |> Enum.sort()
      cond do
        DateTime.diff(now, ndt) > e -> err(403, "expired", "Signed URL expired")
        not Plug.Crypto.secure_compare(sig(key, method, path, q), given) -> err(403, "forbidden", "SignatureDoesNotMatch")
        true -> :ok
      end
    else
      _ -> err(403, "forbidden", "Missing or malformed signed URL parameters")
    end
  end

  # parse 20260101T000000Z
  defp parse_stamp(<<y::binary-4, m::binary-2, d::binary-2, "T", h::binary-2, mi::binary-2, s::binary-2, "Z">>) do
    with {:ok, nd} <- NaiveDateTime.new(String.to_integer(y), String.to_integer(m), String.to_integer(d),
                                        String.to_integer(h), String.to_integer(mi), String.to_integer(s)) do
      DateTime.from_naive(nd, "Etc/UTC")
    end
  rescue
    e in [ArgumentError, FunctionClauseError] ->
      Logger.debug("gcs signed url: bad stamp: #{e.__struct__}")
      :error

    e ->
      Logger.warning("gcs signed url: unexpected stamp error: #{e.__struct__}")
      :error
  end
  defp parse_stamp(_), do: :error

  defp sig(key, method, path, q) do
    canon = q |> Enum.sort() |> URI.encode_query(:rfc3986)
    :crypto.mac(:hmac, :sha256, key, Enum.join([String.upcase(method), path, canon], "\n")) |> Base.encode16(case: :lower)
  end

  # ---- representation ----------------------------------------------------

  def object_json(o) do
    %{"kind" => "storage#object", "id" => "#{o.bucket}/#{o.name}/#{o.generation}", "name" => o.name,
      "bucket" => o.bucket, "generation" => to_string(o.generation),
      "metageneration" => to_string(o.metageneration), "contentType" => o.content_type,
      "size" => to_string(byte_size(o.data)), "md5Hash" => o.md5, "crc32c" => o.crc32c,
      "etag" => Base.encode64(to_string(o.generation)), "updated" => o.updated,
      "timeCreated" => o.updated, "storageClass" => "STANDARD", "metadata" => o.metadata}
  end

  def error_json(%{status: s, reason: r, message: m}),
    do: %{"error" => %{"code" => s, "message" => m, "errors" => [%{"message" => m, "domain" => "global", "reason" => r}]}}

  defp bump(st), do: {%{st | gen: st.gen + 1}, System.os_time(:microsecond) * 1000 + st.gen + 1}
  defp now_iso, do: DateTime.utc_now() |> DateTime.to_iso8601()
end

defmodule Smalt.GCP.Storage.Router do
  @moduledoc """
  GCS wire face: JSON API (`/storage/v1/b/...`), upload API
  (`/upload/storage/v1/b/:b/o`, `/upload/resumable/:id`) and XML API
  (path-style `/:bucket/:object` or host-style `bucket.storage.googleapis.com`).
  A plain Plug; `Smalt.GCP.Storage.Server` holds state. Options:
  `:server` (default `Smalt.GCP.Storage.Server`), `:signing_key` (when set,
  every XML request must carry a valid signed URL; an absent `X-Goog-Signature`
  is refused 403).
  """
  @behaviour Plug
  import Plug.Conn
  alias Smalt.GCP.Storage, as: S
  alias Smalt.GCP.Storage.Server

  @max_body 512 * 1024 * 1024

  def init(opts), do: opts

  def call(conn, opts) do
    conn = fetch_query_params(conn)
    segs = conn.request_path |> String.split("/", trim: true) |> Enum.map(&URI.decode/1)
    srv = Keyword.get(opts, :server, Server)
    host_bucket = host_bucket(conn)

    case route(conn.method, segs, host_bucket) do
      {:json, fun} -> fun.(conn, srv)
      {:xml, bucket, obj} -> xml(conn, srv, bucket, obj, opts)
      :nomatch -> send_err(conn, S.err(404, "notFound", "Not Found") |> elem(1))
    end
  end

  # ---- routing table -----------------------------------------------------
  defp route("POST", ["storage", "v1", "b"], _), do: {:json, &create_bucket/2}
  defp route("GET", ["storage", "v1", "b"], _), do: {:json, &list_buckets/2}
  defp route("GET", ["storage", "v1", "b", b], _), do: {:json, &with_b(&1, &2, b, :get_bucket)}
  defp route("DELETE", ["storage", "v1", "b", b], _), do: {:json, &with_b(&1, &2, b, :del_bucket)}
  defp route("GET", ["storage", "v1", "b", b, "o"], _), do: {:json, &list_objects(&1, &2, b)}
  defp route("GET", ["storage", "v1", "b", b, "o", o], _), do: {:json, &get_object(&1, &2, b, o)}
  defp route("DELETE", ["storage", "v1", "b", b, "o", o], _), do: {:json, &del_object(&1, &2, b, o)}
  defp route("POST", ["storage", "v1", "b", b, "o", o, "compose"], _), do: {:json, &compose(&1, &2, b, o)}
  defp route("POST", ["upload", "storage", "v1", "b", b, "o"], _), do: {:json, &upload(&1, &2, b)}
  defp route("PUT", ["upload", "resumable", id], _), do: {:json, &resume(&1, &2, id)}
  defp route(m, [b | rest], nil) when m in ~w(GET HEAD PUT DELETE) and b not in ["storage", "upload"] and rest != [],
    do: {:xml, b, Enum.join(rest, "/")}
  defp route(m, rest, hb) when is_binary(hb) and m in ~w(GET HEAD PUT DELETE) and rest != [],
    do: {:xml, hb, Enum.join(rest, "/")}
  defp route(_, _, _), do: :nomatch

  defp host_bucket(conn) do
    case String.split(conn.host || "", ".storage.googleapis.com", parts: 2) do
      [b, ""] when b != "" -> b
      _ -> nil
    end
  end

  # ---- JSON handlers -----------------------------------------------------
  defp create_bucket(conn, srv) do
    with {:ok, body, conn} <- read_json(conn) do
      reply(conn, Server.call(srv, &S.create_bucket(&1, body["name"], body)))
    else
      {:halt, conn} -> conn
    end
  end

  defp list_buckets(conn, srv) do
    {:ok, l} = Server.call(srv, fn st -> {:ok, st, elem(S.list_buckets(st), 1)} end)
    reply(conn, {:ok, %{"kind" => "storage#buckets", "items" => l}})
  end

  defp with_b(conn, srv, b, :get_bucket), do: reply(conn, Server.call(srv, fn st -> with {:ok, x} <- S.get_bucket(st, b), do: {:ok, st, x} end))
  defp with_b(conn, srv, b, :del_bucket), do: reply(conn, Server.call(srv, &S.delete_bucket(&1, b)), 204)

  defp list_objects(conn, srv, b) do
    r = Server.call(srv, fn st -> with {:ok, x} <- S.list_objects(st, b, conn.query_params), do: {:ok, st, x} end)

    case r do
      {:ok, %{items: i, prefixes: p}} ->
        reply(conn, {:ok, %{"kind" => "storage#objects", "items" => Enum.map(i, &S.object_json/1), "prefixes" => p}})
      e -> reply(conn, e)
    end
  end

  defp get_object(conn, srv, b, o) do
    case Server.call(srv, fn st -> with {:ok, x} <- S.get_object(st, b, o, conn.query_params), do: {:ok, st, x} end) do
      {:ok, obj} ->
        if conn.query_params["alt"] == "media", do: send_media(conn, obj, true), else: reply(conn, {:ok, S.object_json(obj)})
      e -> reply(conn, e)
    end
  end

  defp del_object(conn, srv, b, o), do: reply(conn, Server.call(srv, &S.delete_object(&1, b, o, conn.query_params)), 204)

  defp compose(conn, srv, b, dest) do
    with {:ok, body, conn} <- read_json(conn) do
      meta = body["destination"] || %{}
      r = Server.call(srv, &S.compose(&1, b, dest, body["sourceObjects"] || [], meta, conn.query_params))
      reply(conn, map_obj(r))
    else
      {:halt, conn} -> conn
    end
  end

  defp upload(conn, srv, b) do
    q = conn.query_params
    pre = q

    case q["uploadType"] do
      "media" ->
        with {:ok, data, conn} <- read_all(conn) do
          meta = %{"contentType" => hd(get_req_header(conn, "content-type") ++ ["application/octet-stream"])}
          reply(conn, map_obj(Server.call(srv, &S.put_object(&1, b, q["name"], data, meta, pre))))
        else
          {:halt, conn} -> conn
        end

      "multipart" ->
        with {:ok, raw, conn} <- read_all(conn) do
          case multipart(conn, raw) do
            {:ok, meta, data} ->
              reply(conn, map_obj(Server.call(srv, &S.put_object(&1, b, meta["name"] || q["name"], data, meta, pre))))
            :error -> send_err(conn, S.err(400, "invalid", "Malformed multipart upload") |> elem(1))
          end
        else
          {:halt, conn} -> conn
        end

      "resumable" ->
        with {:ok, meta, conn} <- read_json(conn) do
          name = meta["name"] || q["name"]
          case Server.call(srv, &S.start_resumable(&1, b, name, meta, pre)) do
            {:ok, id} ->
              loc = "#{conn.scheme}://#{conn.host}:#{conn.port}/upload/resumable/#{id}"
              conn |> put_resp_header("location", loc) |> send_resp(200, "")
            e -> reply(conn, e)
          end
        else
          {:halt, conn} -> conn
        end

      _ -> send_err(conn, S.err(400, "invalid", "Invalid uploadType") |> elem(1))
    end
  end

  defp resume(conn, srv, id) do
    with {:ok, chunk, conn} <- read_all(conn) do
      range = conn |> get_req_header("content-range") |> List.first() |> then(&S.parse_content_range(&1 || "bytes */*"))

      if range == :error do
        send_err(conn, S.err(400, "invalid", "Bad Content-Range") |> elem(1))
      else
        case Server.call(srv, &S.upload_chunk(&1, id, chunk, range)) do
          {:incomplete, n} ->
            conn = if n > 0, do: put_resp_header(conn, "range", "bytes=0-#{n - 1}"), else: conn
            send_resp(conn, 308, "")
          r -> reply(conn, map_obj(r))
        end
      end
    else
      {:halt, conn} -> conn
    end
  end

  # ---- XML API -----------------------------------------------------------
  defp xml(conn, srv, b, o, opts) do
    q = conn.query_params

    with :ok <- check_signed(conn, q, opts) do
      case conn.method do
        m when m in ["GET", "HEAD"] ->
          case Server.call(srv, fn st -> with {:ok, x} <- S.get_object(st, b, o, q), do: {:ok, st, x} end) do
            {:ok, obj} -> send_media(conn, obj, m == "GET")
            {:error, e} -> xml_err(conn, e)
          end

        "PUT" ->
          with {:ok, data, conn} <- read_all(conn, :xml) do
            pre = ifgen_from_header(conn, q)
            meta = %{"contentType" => hd(get_req_header(conn, "content-type") ++ ["application/octet-stream"])}
            case Server.call(srv, &S.put_object(&1, b, o, data, meta, pre)) do
              {:ok, obj} -> conn |> put_resp_header("x-goog-generation", to_string(obj.generation)) |> put_resp_header("etag", "\"" <> Base.encode16(:crypto.hash(:md5, data), case: :lower) <> "\"") |> send_resp(200, "")
              {:error, e} -> xml_err(conn, e)
            end
          else
            {:halt, conn} -> conn
          end

        "DELETE" ->
          case Server.call(srv, &S.delete_object(&1, b, o, ifgen_from_header(conn, q))) do
            :ok -> send_resp(conn, 204, "")
            {:error, e} -> xml_err(conn, e)
          end
      end
    else
      {:error, e} -> xml_err(conn, e)
    end
  end

  defp ifgen_from_header(conn, q) do
    case get_req_header(conn, "x-goog-if-generation-match") do
      [v | _] -> Map.put(q, "ifGenerationMatch", v)
      _ -> q
    end
  end

  defp check_signed(conn, q, opts) do
    case {Keyword.get(opts, :signing_key), q["X-Goog-Signature"]} do
      {key, sig} when is_binary(key) and is_binary(sig) -> S.verify_signed(conn.method, conn.request_path, q, key)
      {key, _} when is_binary(key) -> S.err(403, "forbidden", "Missing or malformed signed URL parameters")
      _ -> :ok
    end
  end

  defp xml_err(conn, %{status: s, reason: r, message: m}) do
    body = "<?xml version='1.0' encoding='UTF-8'?><Error><Code>#{r}</Code><Message>#{Plug.HTML.html_escape(m)}</Message></Error>"
    conn |> put_resp_content_type("application/xml") |> send_resp(s, body)
  end

  # ---- helpers -----------------------------------------------------------
  defp send_media(conn, obj, body?) do
    conn =
      conn
      |> put_resp_header("content-type", obj.content_type)
      |> put_resp_header("x-goog-generation", to_string(obj.generation))
      |> put_resp_header("x-goog-metageneration", to_string(obj.metageneration))
      |> put_resp_header("x-goog-hash", "crc32c=#{obj.crc32c},md5=#{obj.md5}")

    data = obj.data
    case get_req_header(conn, "range") do
      ["bytes=" <> r] when body? ->
        with [a, z] <- String.split(r, "-", parts: 2), {a, ""} <- Integer.parse(a) do
          z = case Integer.parse(z), do: ({n, ""} -> min(n, byte_size(data) - 1); _ -> byte_size(data) - 1)
          conn |> put_resp_header("content-range", "bytes #{a}-#{z}/#{byte_size(data)}") |> send_resp(206, binary_part(data, a, max(z - a + 1, 0)))
        else
          _ -> send_resp(conn, 200, data)
        end
      _ ->
        conn = put_resp_header(conn, "content-length", to_string(byte_size(data)))
        send_resp(conn, 200, if(body?, do: data, else: ""))
    end
  end

  defp map_obj({:ok, obj}), do: {:ok, S.object_json(obj)}
  defp map_obj(other), do: other

  defp reply(conn, r, ok_status \\ 200)
  defp reply(conn, {:ok, body}, st), do: json(conn, st, body)
  defp reply(conn, :ok, st), do: send_resp(conn, st, "")
  defp reply(conn, {:error, e}, _), do: send_err(conn, e)

  defp send_err(conn, e), do: json(conn, e.status, S.error_json(e))

  defp json(conn, status, body), do: conn |> put_resp_content_type("application/json") |> send_resp(status, Jason.encode!(body))

  # Returns {:ok, body, conn} or {:halt, conn} (error response already sent).
  defp read_all(conn, style \\ :json) do
    case Smalt.HTTP.CappedBody.read(conn, @max_body, chunk: 8_000_000) do
      {:ok, b, c} -> {:ok, b, c}
      {:too_large, c} -> {:halt, body_err(c, style, 413, "uploadTooLarge", "Request body too large")}
      {:error, _, c} -> {:halt, body_err(c, style, 400, "invalid", "Request body could not be read")}
    end
  end

  defp read_json(conn) do
    case Smalt.HTTP.CappedBody.read_json(conn, @max_body, chunk: 8_000_000) do
      {:ok, m, c} when is_map(m) -> {:ok, m, c}
      {:ok, _, c} -> {:halt, body_err(c, :json, 400, "parseError", "Invalid JSON body")}
      {:bad_json, c} -> {:halt, body_err(c, :json, 400, "parseError", "Invalid JSON body")}
      {:too_large, c} -> {:halt, body_err(c, :json, 413, "uploadTooLarge", "Request body too large")}
      {:error, _, c} -> {:halt, body_err(c, :json, 400, "invalid", "Request body could not be read")}
    end
  end

  defp body_err(conn, :xml, status, reason, msg), do: xml_err(conn, %{status: status, reason: reason, message: msg})
  defp body_err(conn, :json, status, reason, msg), do: send_err(conn, S.err(status, reason, msg) |> elem(1))

  defp multipart(conn, raw) do
    with [ct | _] <- get_req_header(conn, "content-type"),
         [_, boundary] <- Regex.run(~r/boundary="?([^";]+)"?/, ct),
         [_, p1, p2 | _] <- String.split(raw, "--" <> boundary),
         {:ok, meta} <- Jason.decode(part_body(p1)) do
      data = part_body(p2)
      meta = if ct2 = part_ct(p2), do: Map.put_new(meta, "contentType", ct2), else: meta
      {:ok, meta, data}
    else
      _ -> :error
    end
  end

  defp part_body(p) do
    case String.split(p, "\r\n\r\n", parts: 2) do
      [_, body] -> String.replace_suffix(body, "\r\n", "")
      _ -> ""
    end
  end

  defp part_ct(p) do
    case Regex.run(~r/content-type:\s*([^\r\n]+)/i, p) do
      [_, ct] -> ct
      _ -> nil
    end
  end
end

defmodule Smalt.GCP.Storage.Server do
  @moduledoc """
  GenServer owning the GCS dialect state (`Smalt.GCP.Storage`). All mutation
  is serialized here, so ifGenerationMatch is a true atomic precondition.
  `call/2` applies `fun :: state -> {:ok, st, reply} | {:ok, st} | {:incomplete, st, n} | {:error, _}`.
  """
  use GenServer
  require Logger

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, :ok, name: Keyword.get(opts, :name, __MODULE__))

  def child_spec(opts), do: %{id: Keyword.get(opts, :name, __MODULE__), start: {__MODULE__, :start_link, [opts]}}

  def call(server \\ __MODULE__, fun), do: GenServer.call(server, {:apply, fun})

  def reset(server \\ __MODULE__), do: GenServer.call(server, :reset)

  @impl true
  def init(:ok), do: {:ok, Smalt.GCP.Storage.new()}

  @impl true
  def handle_call(:reset, _f, _s), do: {:reply, :ok, Smalt.GCP.Storage.new()}

  def handle_call({:apply, fun}, _from, st) do
    try do
      case fun.(st) do
        {:ok, st2, reply} -> {:reply, {:ok, reply}, st2}
        {:ok, st2} -> {:reply, :ok, st2}
        {:incomplete, st2, n} -> {:reply, {:incomplete, n}, st2}
        {:error, _} = e -> {:reply, e, st}
      end
    rescue
      e ->
        Logger.error("GCS storage handler crashed: " <> Exception.format(:error, e, __STACKTRACE__))
        {:reply, {:error, %{status: 500, reason: "backendError", message: "Internal error"}}, st}
    end
  end
end
