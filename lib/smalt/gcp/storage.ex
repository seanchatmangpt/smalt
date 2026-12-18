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
      Logger.debug("gcs signed url: bad stamp: " <> Exception.message(e))
      :error

    e ->
      Logger.warning("gcs signed url: unexpected stamp error: " <> Exception.message(e))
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
