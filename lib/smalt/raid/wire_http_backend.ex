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
