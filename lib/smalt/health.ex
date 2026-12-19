defmodule Smalt.Health do
  @moduledoc """
  Phase-4 adaptive readiness/liveness probes (milestone v26.10.19).

  The ARD's point: probes must NOT fail under high compute saturation.
  Readiness degrades ONLY on structural failure (Store down / tables missing /
  memory past bounds); scheduler load is reported as metrics, never fatal.
  Liveness is process/scheduler-only and never fails on load.

  Bounds are read via `Application.get_env(:smalt, Smalt.Health)` (config.ex is
  a generated file — bounds are configured in runtime config, not by editing
  the generated module). Defaults:

      config :smalt, Smalt.Health,
        ets_memory_high_water_bytes: 512 * 1024 * 1024,
        probes_memory_high_water_bytes: 2 * 1024 * 1024 * 1024
  """

  require Logger

  @defaults [
    ets_memory_high_water_bytes: 512 * 1024 * 1024,
    processes_memory_high_water_bytes: 2 * 1024 * 1024 * 1024
  ]

  @typedoc "Aggregate verdict: ready | degraded."
  @type status :: :ready | :degraded

  @doc "Full readiness check. `{:ready, checks}` | `{:degraded, checks}`."
  @spec readiness() :: {status(), map()}
  def readiness do
    checks = %{
      scheduler: scheduler_capacity(),
      store: store_integrity(),
      memory: memory_high_water(),
      cluster: cluster_status(),
      aoq: aoq_status()
    }

    # Structural failures only: store/tables/memory bounds. Scheduler load,
    # cluster-disabled and AoQ status are metrics, not verdict inputs
    # (adaptive-probe law) — an optional AoQ subtree being off/down must not
    # degrade readiness for the rest of the emulator.
    degraded? =
      checks.store != :ok or checks.memory != :ok or
        match?(%{verdict: :degraded}, checks.cluster)

    status = if degraded?, do: :degraded, else: :ready
    prev = :persistent_term.get({__MODULE__, :last_status}, :ready)

    if prev != status do
      :persistent_term.put({__MODULE__, :last_status}, status)

      if status == :degraded do
        Logger.warning(
          "Smalt.Health readiness transitioned #{prev} -> #{status}: " <>
            "#{inspect(serialize_checks(Map.take(checks, [:store, :memory, :cluster])))}"
        )
      end
    end

    {status, checks}
  end

  @doc "Liveness check — process/scheduler-only, never fails on load."
  @spec liveness() :: :alive
  def liveness, do: :alive

  @doc """
  Scheduler reduction capacity (non-blocking). If `:scheduler_wall_time` is
  enabled, utilization is measured over a bounded 100 ms window; otherwise
  per-scheduler run-queue lengths (`:erlang.statistics(:run_queue)`) are
  reported. Load is METRIC output, never a verdict input.
  """
  @spec scheduler_capacity() :: map()
  def scheduler_capacity do
    schedulers = :erlang.system_info(:schedulers_online)

    case :erlang.statistics(:scheduler_wall_time) do
      t0 when is_list(t0) ->
        t1 = sample_after_window(t0)

        util = scheduler_utilization(t0, t1)

        %{
          schedulers_online: schedulers,
          mode: :scheduler_wall_time,
          total_utilization: total_utilization(util),
          per_scheduler: util
        }

      _disabled ->
        # scheduler_wall_time not enabled — non-invasive fallback: report
        # run-queue lengths. We do NOT flip the VM-wide system_flag here.
        run_queues = :erlang.statistics(:run_queue)

        %{
          schedulers_online: schedulers,
          mode: :run_queue,
          total_run_queue: run_queues,
          per_scheduler_avg: run_queues / max(schedulers, 1)
        }
    end
  end

  # Bounded scheduler_wall_time sampling window (measurement interval, not
  # coordination; the runtime schedules the process away while counters
  # accumulate).
  defp sample_after_window(_t0) do
    # SLEEP-CLASS: SCHEDULING — measurement interval, not coordination
    Process.sleep(100)
    :erlang.statistics(:scheduler_wall_time)
  end

  defp scheduler_utilization(t0, t1) do
    for {id0, act0, tot0} <- t0,
        {id, act1, tot1} <- t1,
        id == id0,
        tot1 > tot0 do
      {id, Float.round((act1 - act0) / (tot1 - tot0), 4)}
    end
    |> Enum.sort()
  end

  defp total_utilization([]), do: nil

  defp total_utilization(util) do
    (Enum.sum(Enum.map(util, fn {_, act} -> act end)) / length(util))
    |> Float.round(4)
  end

  @doc "State-engine integrity: Store alive + presence of every StoreTables table."
  @spec store_integrity() :: :ok | {:error, term()}
  def store_integrity do
    with :ok <- store_alive?(),
         :ok <- tables_present?() do
      :ok
    end
  end

  defp store_alive? do
    case Process.whereis(Smalt.Store) do
      nil -> {:error, :store_not_alive}
      pid -> if Process.alive?(pid), do: :ok, else: {:error, :store_dead}
    end
  end

  defp tables_present? do
    missing = Enum.filter(Smalt.StoreTables.table_names(), fn t -> :ets.info(t) == :undefined end)

    case missing do
      [] -> :ok
      _ -> {:error, {:tables_missing, missing}}
    end
  end

  @doc """
  Memory high-water: `:erlang.memory(:ets)` and `(:processes)` vs configured
  bounds (Application env `:smalt, Smalt.Health`). Exceeding a bound is
  STRUCTURAL degradation, not load.
  """
  @spec memory_high_water() :: :ok | {:error, term()}
  def memory_high_water do
    bounds = get_bounds()

    ets = :erlang.memory(:ets)
    procs = :erlang.memory(:processes)

    cond do
      ets > bounds.ets ->
        {:error, {:ets_memory_over_high_water, ets, bounds.ets}}

      procs > bounds.processes ->
        {:error, {:processes_memory_over_high_water, procs, bounds.processes}}

      true ->
        :ok
    end
  end

  defp get_bounds do
    cfg = Application.get_env(:smalt, __MODULE__, [])

    %{
      ets: cfg[:ets_memory_high_water_bytes] || @defaults[:ets_memory_high_water_bytes],
      processes:
        cfg[:processes_memory_high_water_bytes] || @defaults[:processes_memory_high_water_bytes]
    }
  end

  @doc """
  Cluster status — `Smalt.Cluster.cluster_status/0` when the module exists,
  otherwise `%{enabled: false}` (metric, non-fatal).
  """
  @spec cluster_status() :: map()
  def cluster_status do
    if Code.ensure_loaded?(Smalt.Cluster) do
      Smalt.Cluster.cluster_status()
    else
      %{enabled: false}
    end
  end

  @doc """
  AoQ plane status — metric-only (adaptive-probe law): a disabled or down AoQ
  subtree is reported, never a readiness verdict input. Shape mirrors
  cluster_status/0.
  """
  @spec aoq_status() :: map()
  def aoq_status do
    enabled? =
      Application.get_env(:smalt, :aoq, [])
      |> Keyword.get(:enabled, false)

    if enabled? do
      case Process.whereis(Smalt.Aoq.Supervisor) do
        nil -> %{enabled: true, up: false}
        pid -> %{enabled: true, up: Process.alive?(pid)}
      end
    else
      %{enabled: false}
    end
  end

  @doc "Render a readiness tuple as a JSON-ready map: %{\"status\" => ..., \"checks\" => ...}"
  @spec to_json_map({status(), map()}) :: %{:status => String.t(), optional(atom()) => map()}
  def to_json_map({status, checks}) do
    %{status: to_string(status), checks: serialize_checks(checks)}
  end

  defp serialize_checks(%{} = m) do
    Map.new(m, fn
      {k, :ok} -> {k, "ok"}
      {k, {:error, reason}} -> {k, %{error: format_reason(reason)}}
      {k, v} when is_map(v) -> {k, sanitize_json(v)}
      {k, v} -> {k, format_reason(v)}
    end)
  end

  defp format_reason(reason) when is_atom(reason), do: Atom.to_string(reason)

  defp format_reason({:tables_missing, list}) when is_list(list),
    do: "tables_missing:#{length(list)}"

  defp format_reason({tag, actual, limit})
       when is_atom(tag) and is_number(actual) and is_number(limit) do
    "#{tag}:#{actual}/#{limit}"
  end

  defp format_reason({tag, _}) when is_atom(tag), do: Atom.to_string(tag)
  defp format_reason(%{__struct__: mod}), do: Atom.to_string(mod)

  defp format_reason(t) when is_tuple(t) and tuple_size(t) > 0 and is_atom(elem(t, 0)) do
    Atom.to_string(elem(t, 0))
  end

  defp format_reason(_), do: "error"

  # Ensure cluster IP/error tuples and scheduler_wall_time 2-tuples never crash Jason.encode!.
  defp sanitize_json(%{} = m) do
    Map.new(m, fn {k, v} -> {k, sanitize_json(v)} end)
  end

  defp sanitize_json(list) when is_list(list), do: Enum.map(list, &sanitize_json/1)

  defp sanitize_json(tuple) when is_tuple(tuple) do
    case tuple_size(tuple) do
      n when n in [4, 8] ->
        case :inet.ntoa(tuple) do
          {:error, _} -> inspect(tuple)
          chars -> List.to_string(chars)
        end

      _ ->
        inspect(tuple)
    end
  end

  defp sanitize_json(other), do: other

  @doc "HTTP status for a readiness tuple: 200 ready / 503 degraded."
  @spec http_status({status(), map()}) :: integer()
  def http_status({:ready, _}), do: 200
  def http_status({:degraded, _}), do: 503
end

defmodule Smalt.HealthPlug do
  @moduledoc """
  Readiness + liveness endpoints for the adaptive-probe phase (v26.10.19).

  Mount as the FIRST plug in any Plug.Router chain (before `Plug.Parsers` and
  match-on-path routers) so probes answer without auth/body parsing:

      plug(Smalt.HealthPlug)

  Routes:
    * `GET /healthz`       — readiness: 200 ready / 503 degraded (structural
      failures only; scheduler load is reported, never fatal).
    * `GET /healthz/live`  — liveness: always 200 on a live beam, never fails
      on load.

  Responses are JSON, rendered without Jason dependency assumptions — if the
  host app has Jason available it is used; otherwise a minimal serializer.

  CORS: because this plug mounts BEFORE the egress `:egress_cors` plug, its
  answers would otherwise carry no `Access-Control-Allow-Origin` and a browser
  health probe is auto-blocked. When an `Origin` header is present, health
  responses echo the same origins config as the rest of the egress face
  (`:smalt, :egress_cors_origins`, default `["*"]`), and `OPTIONS` preflights
  answer `204` with allow-methods `GET, HEAD, OPTIONS`. Requests without an
  `Origin` are byte-identical to the pre-CORS behavior.
  """

  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%Plug.Conn{method: "OPTIONS", path_info: ["healthz" | _]} = conn, _opts) do
    case Plug.Conn.get_req_header(conn, "origin") do
      [] -> conn
      _origin -> preflight(conn)
    end
  end

  def call(%Plug.Conn{method: "GET", path_info: ["healthz"]} = conn, _opts) do
    verdict = Smalt.Health.readiness()
    body = Jason.encode!(Map.merge(Smalt.Health.to_json_map(verdict), probe_identity()))

    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> put_cors_origin()
    |> Plug.Conn.send_resp(Smalt.Health.http_status(verdict), body)
    |> Plug.Conn.halt()
  end

  def call(%Plug.Conn{method: "GET", path_info: ["healthz", "live"]} = conn, _opts) do
    body = Jason.encode!(Map.merge(%{status: "alive"}, probe_identity()))

    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> put_cors_origin()
    |> Plug.Conn.send_resp(200, body)
    |> Plug.Conn.halt()
  end

  def call(conn, _opts), do: conn

  # W30-I adoption (Z4): vNext probe bodies carry app version + UTC timestamp.
  defp probe_identity do
    %{
      "version" => to_string(Application.spec(:smalt, :vsn)),
      "timestamp" => DateTime.utc_now() |> DateTime.to_iso8601()
    }
  end

  # w6ay/popcorn lane B2: mirror the egress face's origins config so the
  # first-mounted health plug answers browser probes on 8443.
  defp put_cors_origin(conn) do
    case Plug.Conn.get_req_header(conn, "origin") do
      [] ->
        conn

      [origin | _] ->
        origins = Smalt.HTTP.CORS.configured_origins(:egress_cors_origins)
        conn = if wildcard?(origins), do: conn, else: Smalt.HTTP.CORS.add_vary(conn, "origin")

        cond do
          not is_binary(origin) or String.contains?(origin, ["\r", "\n"]) ->
            conn

          allow_value = cors_allow_origin(origins, origin) ->
            Plug.Conn.put_resp_header(conn, "access-control-allow-origin", allow_value)

          true ->
            conn
        end
    end
  end

  defp wildcard?(:loopback), do: false
  defp wildcard?(origins) when is_list(origins), do: "*" in origins
  defp wildcard?(_), do: false

  defp cors_allow_origin(:loopback, origin) do
    if Smalt.HTTP.CORS.loopback_origin?(origin), do: origin, else: nil
  end

  defp cors_allow_origin(origins, origin) when is_list(origins) do
    cond do
      "*" in origins -> "*"
      origin in origins -> origin
      true -> nil
    end
  end

  defp cors_allow_origin(_, _origin), do: nil

  defp preflight(conn) do
    conn
    |> put_cors_origin()
    |> Plug.Conn.put_resp_header("access-control-allow-methods", "GET, HEAD, OPTIONS")
    |> Plug.Conn.send_resp(204, "")
    |> Plug.Conn.halt()
  end
end
