defmodule Smalt.AWS.S3 do
  @moduledoc """
  S3 dialect core (AS1): pure functions over an immutable state map, plus
  `Smalt.AWS.S3.Server` (Agent) owning state. Errors:
  `{:error, %{status, code, message}}` using S3 error codes.
  """

  def new, do: %{buckets: %{}, objects: %{}, uploads: %{}, seq: 0}
  def err(status, code, msg), do: {:error, %{status: status, code: code, message: msg}}

  def etag(body), do: "\"" <> (:crypto.hash(:md5, body) |> Base.encode16(case: :lower)) <> "\""
  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  def valid_bucket?(n), do: is_binary(n) and Regex.match?(~r/^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$/, n)

  def create_bucket(st, n) do
    cond do
      not valid_bucket?(n) -> err(400, "InvalidBucketName", "The specified bucket is not valid.")
      st.buckets[n] -> err(409, "BucketAlreadyOwnedByYou", "Your previous request to create the named bucket succeeded and you already own it.")
      true -> {:ok, put_in(st.buckets[n], %{created: now()})}
    end
  end

  def head_bucket(st, n), do: if(st.buckets[n], do: :ok, else: err(404, "NoSuchBucket", "The specified bucket does not exist"))

  def delete_bucket(st, n) do
    with :ok <- head_bucket(st, n) do
      if Enum.any?(st.objects, fn {{b, _}, _} -> b == n end),
        do: err(409, "BucketNotEmpty", "The bucket you tried to delete is not empty"),
        else: {:ok, %{st | buckets: Map.delete(st.buckets, n)}}
    end
  end

  def list_buckets(st), do: st.buckets |> Enum.map(fn {n, b} -> {n, b.created} end) |> Enum.sort()

  @doc "opts: if_match, if_none_match (\"*\" or etag), content_type, meta, legal_hold, retain_until, now"
  def put_object(st, b, k, body, opts \\ %{}) do
    with :ok <- head_bucket(st, b),
         cur = st.objects[{b, k}],
         :ok <- worm_guard(cur, opts[:now], :overwrite),
         :ok <- precondition(cur, opts) do
      o = %{
        body: body,
        etag: etag(body),
        size: byte_size(body),
        modified: opts[:now] || now(),
        content_type: opts[:content_type] || "binary/octet-stream",
        meta: opts[:meta] || %{},
        legal_hold: merge_legal_hold(cur, opts),
        retain_until: merge_retain_until(cur, opts)
      }
      {:ok, put_in(st.objects[{b, k}], o), o}
    end
  end

  def put_object_legal_hold(st, b, k, status) when status in [:ON, :OFF, true, false] do
    with {:ok, o} <- get_object(st, b, k) do
      hold = status in [:ON, true]
      o2 = Map.put(o, :legal_hold, hold)
      {:ok, put_in(st.objects[{b, k}], o2), o2}
    end
  end

  def put_object_retention(st, b, k, %DateTime{} = retain_until) do
    with {:ok, o} <- get_object(st, b, k) do
      case Map.get(o, :retain_until) do
        %DateTime{} = existing ->
          if DateTime.compare(retain_until, existing) == :lt do
            err(403, "AccessDenied", "Object WORM retention period cannot be shortened.")
          else
            o2 = Map.put(o, :retain_until, retain_until)
            {:ok, put_in(st.objects[{b, k}], o2), o2}
          end

        _ ->
          o2 = Map.put(o, :retain_until, retain_until)
          {:ok, put_in(st.objects[{b, k}], o2), o2}
      end
    end
  end

  def put_object_retention(st, b, k, nil) do
    with {:ok, o} <- get_object(st, b, k) do
      case Map.get(o, :retain_until) do
        %DateTime{} ->
          err(403, "AccessDenied", "Object WORM retention period cannot be cleared.")

        _ ->
          {:ok, st, o}
      end
    end
  end

  defp merge_legal_hold(cur, opts) do
    cur_hold = (cur && Map.get(cur, :legal_hold, false)) == true
    cur_hold or Map.get(opts, :legal_hold, false) in [true, :ON]
  end

  defp merge_retain_until(cur, opts) do
    cur_ret = cur && Map.get(cur, :retain_until)
    opt_ret = Map.get(opts, :retain_until)

    case {cur_ret, opt_ret} do
      {%DateTime{} = c, %DateTime{} = n} ->
        if DateTime.compare(n, c) == :gt, do: n, else: c

      {%DateTime{} = c, _} ->
        c

      {_, %DateTime{} = n} ->
        n

      _ ->
        nil
    end
  end

  defp worm_guard(nil, _now_opt, _op), do: :ok

  defp worm_guard(cur, now_opt, _op) do
    ts = now_opt || now()

    cond do
      Map.get(cur, :legal_hold, false) == true ->
        err(403, "AccessDenied", "Object is under WORM legal hold and cannot be modified or deleted.")

      match?(%DateTime{}, Map.get(cur, :retain_until)) and
          DateTime.compare(cur.retain_until, ts) == :gt ->
        err(403, "AccessDenied", "Object is under WORM retention until #{DateTime.to_iso8601(cur.retain_until)}.")

      true ->
        :ok
    end
  end

  defp precondition(cur, opts) do
    cond do
      opts[:if_none_match] == "*" and cur != nil -> err(412, "PreconditionFailed", "At least one of the pre-conditions you specified did not hold")
      opts[:if_match] && (cur == nil or cur.etag != opts[:if_match]) ->
        if cur == nil, do: err(404, "NoSuchKey", "The specified key does not exist."), else: err(412, "PreconditionFailed", "At least one of the pre-conditions you specified did not hold")
      true -> :ok
    end
  end

  def get_object(st, b, k) do
    with :ok <- head_bucket(st, b) do
      case st.objects[{b, k}] do
        nil -> err(404, "NoSuchKey", "The specified key does not exist.")
        o -> {:ok, o}
      end
    end
  end

  def delete_object(st, b, k, opts \\ %{}) do
    with :ok <- head_bucket(st, b),
         cur = st.objects[{b, k}],
         :ok <- worm_guard(cur, opts[:now], :delete),
         :ok <- if(opts[:if_match], do: precondition(cur, opts), else: :ok) do
      {:ok, %{st | objects: Map.delete(st.objects, {b, k})}}
    end
  end

  @doc "ListObjectsV2: opts prefix, delimiter, max_keys, start_after (continuation token = last key)."
  def list_objects(st, b, opts \\ %{}) do
    with :ok <- head_bucket(st, b) do
      prefix = opts[:prefix] || ""
      after_k = opts[:start_after] || ""
      max = opts[:max_keys] || 1000

      keys =
        for({{^b, k}, o} <- st.objects, String.starts_with?(k, prefix), k > after_k, do: {k, o}) |> Enum.sort_by(&elem(&1, 0))

      {entries, _} =
        Enum.map_reduce(keys, MapSet.new(), fn {k, o}, seen ->
          rest = binary_part(k, byte_size(prefix), byte_size(k) - byte_size(prefix))
          with d when d != nil and d != "" <- opts[:delimiter],
               [head, _] <- String.split(rest, d, parts: 2) do
            cp = prefix <> head <> d
            if MapSet.member?(seen, cp), do: {nil, seen}, else: {{:prefix, cp}, MapSet.put(seen, cp)}
          else
            _ -> {{:object, k, o}, seen}
          end
        end)

      entries = Enum.reject(entries, &is_nil/1)
      truncated = length(entries) > max
      page = Enum.take(entries, max)
      last = case List.last(page) do {:prefix, p} -> p; {:object, k, _} -> k; nil -> nil end
      {:ok, %{entries: page, truncated: truncated, next: if(truncated, do: last)}}
    end
  end

  # ---- multipart ---------------------------------------------------------

  def create_multipart(st, b, k, opts \\ %{}) do
    with :ok <- head_bucket(st, b) do
      id = "upl-" <> Integer.to_string(st.seq + 1)
      {:ok, %{st | seq: st.seq + 1, uploads: Map.put(st.uploads, id, %{b: b, k: k, parts: %{}, opts: opts})}, id}
    end
  end

  def upload_part(st, id, n, body) do
    case st.uploads[id] do
      nil -> err(404, "NoSuchUpload", "The specified upload does not exist.")
      _ when n not in 1..10_000 -> err(400, "InvalidArgument", "Part number must be an integer between 1 and 10000")
      _ -> {:ok, put_in(st.uploads[id].parts[n], body), etag(body)}
    end
  end

  @doc "parts: [{n, etag}] ascending. Non-final parts must be >= 5 MiB unless min_part: 0."
  def complete_multipart(st, id, parts, opts \\ %{}) do
    min_part = Map.get(opts, :min_part, 5 * 1024 * 1024)

    case st.uploads[id] do
      nil -> err(404, "NoSuchUpload", "The specified upload does not exist.")
      u ->
        ns = Enum.map(parts, &elem(&1, 0))

        cond do
          parts == [] or ns != Enum.sort(ns) or ns != Enum.uniq(ns) -> err(400, "InvalidPartOrder", "The list of parts was not in ascending order.")
          Enum.any?(parts, fn {n, e} -> u.parts[n] == nil or etag(u.parts[n]) != e end) -> err(400, "InvalidPart", "One or more of the specified parts could not be found.")
          Enum.any?(Enum.drop(ns, -1), fn n -> byte_size(u.parts[n]) < min_part end) -> err(400, "EntityTooSmall", "Your proposed upload is smaller than the minimum allowed object size.")
          true ->
            cur = st.objects[{u.b, u.k}]

            with :ok <- worm_guard(cur, opts[:now], :overwrite) do
              body = Enum.map_join(ns, "", &u.parts[&1])
              digest = ns |> Enum.map(fn n -> :crypto.hash(:md5, u.parts[n]) end) |> IO.iodata_to_binary() |> then(&:crypto.hash(:md5, &1)) |> Base.encode16(case: :lower)
              o = %{
                body: body,
                etag: "\"#{digest}-#{length(ns)}\"",
                size: byte_size(body),
                modified: opts[:now] || now(),
                content_type: u.opts[:content_type] || "binary/octet-stream",
                meta: %{},
                legal_hold: merge_legal_hold(cur, u.opts) or merge_legal_hold(nil, opts),
                retain_until: merge_retain_until(%{retain_until: merge_retain_until(cur, u.opts)}, opts)
              }
              {:ok, %{st | objects: Map.put(st.objects, {u.b, u.k}, o), uploads: Map.delete(st.uploads, id)}, o}
            end
        end
    end
  end

  def abort_multipart(st, id) do
    if st.uploads[id], do: {:ok, %{st | uploads: Map.delete(st.uploads, id)}}, else: err(404, "NoSuchUpload", "The specified upload does not exist.")
  end

  defmodule Server do
    @moduledoc "Agent owning S3 state; `update/2` runs a state->{:ok,st,v}|{:error,_} fn atomically."
    use Agent
    def start_link(opts), do: Agent.start_link(&Smalt.AWS.S3.new/0, name: Keyword.fetch!(opts, :name))
    def child_spec(opts), do: %{id: Keyword.fetch!(opts, :name), start: {__MODULE__, :start_link, [opts]}}
    def read(s, f), do: Agent.get(s, f)

    def update(s, f) do
      Agent.get_and_update(s, fn st ->
        case f.(st) do
          {:ok, st2, v} -> {{:ok, v}, st2}
          {:ok, st2} -> {{:ok, nil}, st2}
          {:error, _} = e -> {e, st}
        end
      end)
    end
  end
end

defmodule Smalt.AWS.S3.Router do
  @moduledoc """
  S3 REST path-style wire face (AS1). Plug; opts: `server:` (S3.Server name),
  `creds:` (%{akid => secret} or fun), `verify:` (default true), `min_part:`.
  Claims only conns whose Authorization is AWS4-HMAC-SHA256 with scope service
  `s3`; others pass through. MOUNT (coordinator, egress_router.ex):
  `plug(Smalt.AWS.S3.Router, server: Smalt.AWS.S3.Default, creds: ...)`.
  """
  @behaviour Plug
  import Plug.Conn
  alias Smalt.AWS.{S3, SigV4}
  alias Smalt.AWS.S3.Server

  def init(o), do: o

  def call(conn, opts) do
    case get_req_header(conn, "authorization") do
      ["AWS4-HMAC-SHA256" <> _ = a] ->
        case SigV4.parse_auth(a) do
          {:ok, %{service: "s3"}} -> conn |> serve(opts) |> halt()
          _ -> conn
        end

      _ -> conn
    end
  end

  defp serve(conn, opts) do
    case Smalt.HTTP.CappedBody.read(conn, 64_000_000) do
      {:ok, body, conn} -> serve_body(conn, body, opts)
      {:too_large, conn} -> error(conn, 413, "EntityTooLarge", "Your proposed upload exceeds the maximum allowed size")
      {:error, _reason, conn} -> error(conn, 400, "IncompleteBody", "The request body terminated unexpectedly")
    end
  end

  defp serve_body(conn, body, opts) do
    case if(Keyword.get(opts, :verify, true), do: SigV4.verify(conn, body, Keyword.fetch!(opts, :creds)), else: {:ok, nil}) do
      {:ok, _} -> route(conn, body, opts)
      {:error, :mismatch} -> error(conn, 403, "SignatureDoesNotMatch", "The request signature we calculated does not match the signature you provided.")
      {:error, :unknown_key} -> error(conn, 403, "InvalidAccessKeyId", "The AWS Access Key Id you provided does not exist in our records.")
      {:error, _} -> error(conn, 403, "AccessDenied", "Access Denied")
    end
  end

  defp route(conn, body, opts) do
    s = Keyword.fetch!(opts, :server)
    q = conn.query_string |> URI.decode_query()
    segs = conn.request_path |> String.split("/", trim: true) |> Enum.map(&URI.decode/1)

    case {conn.method, segs} do
      {"GET", []} -> xml(conn, 200, list_buckets_xml(Server.read(s, &S3.list_buckets/1)))
      {m, [b]} -> bucket(conn, m, b, q, s)
      {m, [b | rest]} -> object(conn, m, b, Enum.join(rest, "/"), q, body, s, opts)
      _ -> error(conn, 405, "MethodNotAllowed", "The specified method is not allowed against this resource.")
    end
  end

  # nil passes through as {:ok, nil}; non-integer text is :error (never raises).
  defp parse_int(nil), do: {:ok, nil}

  defp parse_int(s) when is_binary(s) do
    with true <- Regex.match?(~r/\A[0-9]+\z/, s),
         {n, ""} <- Integer.parse(s) do
      {:ok, n}
    else
      _ -> :error
    end
  end

  defp invalid_argument(conn, msg), do: error(conn, 400, "InvalidArgument", msg)

  defp bucket(conn, "PUT", b, _q, s), do: reply(conn, Server.update(s, &S3.create_bucket(&1, b)), fn _ -> send_resp(put_resp_header(conn, "location", "/" <> b), 200, "") end)
  defp bucket(conn, "HEAD", b, _q, s), do: reply(conn, Server.read(s, &S3.head_bucket(&1, b)), fn _ -> send_resp(conn, 200, "") end, true)
  defp bucket(conn, "DELETE", b, _q, s), do: reply(conn, Server.update(s, &S3.delete_bucket(&1, b)), fn _ -> send_resp(conn, 204, "") end)

  defp bucket(conn, "GET", b, q, s) do
    with {:ok, max_keys} <- parse_int(q["max-keys"]) do
      o = %{prefix: q["prefix"], delimiter: q["delimiter"], start_after: q["continuation-token"] || q["start-after"],
            max_keys: max_keys}
      reply(conn, Server.read(s, &S3.list_objects(&1, b, o)), fn r -> xml(conn, 200, list_xml(b, q, r)) end)
    else
      :error -> invalid_argument(conn, "max-keys must be an integer")
    end
  end

  defp bucket(conn, _, _, _, _), do: error(conn, 405, "MethodNotAllowed", "The specified method is not allowed against this resource.")

  defp object(conn, "POST", b, k, %{"uploads" => _}, _body, s, _o) do
    ct = hdr(conn, "content-type")
    reply(conn, Server.update(s, &S3.create_multipart(&1, b, k, %{content_type: ct})), fn id ->
      xml(conn, 200, ~s(<InitiateMultipartUploadResult><Bucket>#{esc(b)}</Bucket><Key>#{esc(k)}</Key><UploadId>#{id}</UploadId></InitiateMultipartUploadResult>))
    end)
  end

  defp object(conn, "POST", b, k, %{"uploadId" => id}, body, s, o) do
    parts = Regex.scan(~r/<Part>\s*<PartNumber>(\d+)<\/PartNumber>\s*<ETag>(.*?)<\/ETag>\s*<\/Part>/s, body)
            |> Enum.flat_map(fn [_, n, e] ->
              case parse_int(n) do
                {:ok, num} when is_integer(num) -> [{num, String.replace(e, "&quot;", "\"")}]
                _ -> []
              end
            end)
    reply(conn, Server.update(s, &S3.complete_multipart(&1, id, parts, %{min_part: Keyword.get(o, :min_part, 5 * 1024 * 1024)})), fn obj ->
      xml(conn, 200, ~s(<CompleteMultipartUploadResult><Bucket>#{esc(b)}</Bucket><Key>#{esc(k)}</Key><ETag>#{esc(obj.etag)}</ETag></CompleteMultipartUploadResult>))
    end)
  end

  defp object(conn, "PUT", _b, _k, %{"uploadId" => id, "partNumber" => n}, body, s, _o) do
    case parse_int(n) do
      {:ok, num} when is_integer(num) ->
        reply(conn, Server.update(s, &S3.upload_part(&1, id, num, body)), fn e -> send_resp(put_resp_header(conn, "etag", e), 200, "") end)

      _ ->
        invalid_argument(conn, "Part number must be an integer between 1 and 10000, inclusive")
    end
  end

  defp object(conn, "DELETE", _b, _k, %{"uploadId" => id}, _body, s, _o), do: reply(conn, Server.update(s, &S3.abort_multipart(&1, id)), fn _ -> send_resp(conn, 204, "") end)

  defp object(conn, "PUT", b, k, _q, body, s, _o) do
    opts = %{if_match: hdr(conn, "if-match"), if_none_match: hdr(conn, "if-none-match"), content_type: hdr(conn, "content-type")}
    reply(conn, Server.update(s, &S3.put_object(&1, b, k, body, opts)), fn o -> send_resp(put_resp_header(conn, "etag", o.etag), 200, "") end)
  end

  defp object(conn, m, b, k, _q, _body, s, _o) when m in ["GET", "HEAD"] do
    reply(conn, Server.read(s, &S3.get_object(&1, b, k)), fn o ->
      inm = hdr(conn, "if-none-match")
      im = hdr(conn, "if-match")

      conn =
        conn
        |> put_resp_header("etag", o.etag)
        |> put_resp_header("content-type", o.content_type)
        |> put_resp_header("last-modified", Calendar.strftime(o.modified, "%a, %d %b %Y %H:%M:%S GMT"))

      cond do
        im && im != o.etag -> error(conn, 412, "PreconditionFailed", "At least one of the pre-conditions you specified did not hold")
        inm && inm == o.etag -> send_resp(conn, 304, "")
        m == "HEAD" -> conn |> put_resp_header("content-length", Integer.to_string(o.size)) |> send_resp(200, "")
        true -> send_resp(conn, 200, o.body)
      end
    end, m == "HEAD")
  end

  defp object(conn, "DELETE", b, k, _q, _body, s, _o) do
    opts = %{if_match: hdr(conn, "if-match")}
    reply(conn, Server.update(s, &S3.delete_object(&1, b, k, opts)), fn _ -> send_resp(conn, 204, "") end)
  end

  defp object(conn, _, _, _, _, _, _, _), do: error(conn, 405, "MethodNotAllowed", "The specified method is not allowed against this resource.")

  defp reply(conn, res, ok, head? \\ false)
  defp reply(conn, {:error, e}, _ok, head?), do: if(head?, do: send_resp(conn, e.status, ""), else: error(conn, e.status, e.code, e.message))
  defp reply(_conn, {:ok, v}, ok, _), do: ok.(v)
  defp reply(_conn, :ok, ok, _), do: ok.(nil)
  defp reply(_conn, v, ok, _), do: ok.(v)

  defp hdr(conn, n), do: List.first(get_req_header(conn, n))

  defp xml(conn, status, body), do: conn |> put_resp_content_type("application/xml") |> send_resp(status, ~s(<?xml version="1.0" encoding="UTF-8"?>) <> body)
  def error(conn, status, code, msg), do: xml(conn, status, "<Error><Code>#{code}</Code><Message>#{esc(msg)}</Message></Error>")

  defp esc(s), do: s |> to_string() |> String.replace("&", "&amp;") |> String.replace("<", "&lt;") |> String.replace(">", "&gt;")

  defp list_buckets_xml(bs), do: "<ListAllMyBucketsResult><Buckets>" <> Enum.map_join(bs, fn {n, t} -> "<Bucket><Name>#{esc(n)}</Name><CreationDate>#{DateTime.to_iso8601(t)}</CreationDate></Bucket>" end) <> "</Buckets></ListAllMyBucketsResult>"

  defp list_xml(b, q, r) do
    items = Enum.map_join(r.entries, fn
      {:prefix, p} -> "<CommonPrefixes><Prefix>#{esc(p)}</Prefix></CommonPrefixes>"
      {:object, k, o} -> "<Contents><Key>#{esc(k)}</Key><ETag>#{esc(o.etag)}</ETag><Size>#{o.size}</Size></Contents>"
    end)
    tok = if r.next, do: "<NextContinuationToken>#{esc(r.next)}</NextContinuationToken>", else: ""
    "<ListBucketResult><Name>#{esc(b)}</Name><Prefix>#{esc(q["prefix"] || "")}</Prefix><KeyCount>#{length(r.entries)}</KeyCount><IsTruncated>#{r.truncated}</IsTruncated>#{tok}#{items}</ListBucketResult>"
  end
end
