defmodule Smalt.Egress.LatencyPlug do
  @moduledoc """
  Config-gated added latency for the egress listener (latency-realism lane).

  Wraps `Smalt.EgressRouter` on the data-plane Bandit listener. When the
  gate is OFF (default: no `:latency` application env and no
  `SMALT_LATENCY_*` env vars) the plug costs ONE `Application.get_env/2`
  call and then delegates straight to the router — no clock reads, no RNG,
  no sleeps. The config-off court fences this path at <= 1.5x baseline.

  When the gate is ON, each request samples a delay from a two-point
  distribution described by `:p50_ms` and `:p99_ms`: the injected RNG draw
  lands on `p50_ms` with probability 0.99 and on `p99_ms` otherwise —
  the tail is exercisable deterministically in tests by pinning the RNG.
  The delay is applied as one `Process.sleep/1` in the connection process
  (the handler genuinely models a real-world network interval).

  ## Configuration

  Resolution order (first match wins):

    1. `config :smalt, :latency, [p50_ms: n, p99_ms: n, planes: %{}, rng: fun]`
       — a keyword list. `:planes` maps a plane key to its own
       `[p50_ms:, p99_ms:]`; `:_` is the catch-all plane.

  ### ARM control-plane route classes (AZURE-FIDELITY lane 18)

  ARM-shaped paths (`/subscriptions/...`, `/providers/...`) do not key on the
  first path segment; they classify into ROUTE CLASSES:

    * `"deployments"` — `*/providers/Microsoft.Resources/deployments*`
      (deployment PUT / status-poll; real Azure is slow here: p99 ~800ms)
    * `"graph"` — `POST /providers/Microsoft.ResourceGraph/resources`
      (graph queries; p99 ~150ms)
    * `"cost"` — `*/providers/Microsoft.CostManagement/query`
      (cost queries; p99 ~400ms)

  A class absent from the configured `:planes` map falls back to the built-in
  default profile (deployments 250/800, graph 60/150, cost 150/400), so arming
  the gate alone buys realistic control-plane latency. The built-in profile
  never arms the gate by itself — `:latency` staying `:off` keeps every path
  undelayed.
    2. `SMALT_LATENCY_P50_MS` / `SMALT_LATENCY_P99_MS` env vars.
    3. OFF.

  `:rng` is an injectable zero-arity fun returning a float in [0.0, 1.0)
  (deterministic tests pin it); default is `:rand.uniform/0`.

  ## Example

      config :smalt, :latency,
        p50_ms: 120,
        p99_ms: 800,
        planes: %{"keys" => [p50_ms: 800, p99_ms: 1600]}
  """

  @behaviour Plug

  @tail_probability 0.99

  # AZURE-FIDELITY lane 18: built-in per-route-class profile for the ARM
  # control plane (deployment PUT/status-poll p99 ~800ms, graph ~150ms,
  # cost ~400ms). Applied to ARM route classes missing from the configured
  # `:planes` map; never arms the gate by itself.
  @arm_default_profile %{
    "deployments" => [p50_ms: 250, p99_ms: 800],
    "graph" => [p50_ms: 60, p99_ms: 150],
    "cost" => [p50_ms: 150, p99_ms: 400]
  }

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, opts) do
    case resolve() do
      :off ->
        # Gate-off fast path: single get_env, zero clock/RNG/sleep work.
        router(opts).call(conn, [])

      cfg ->
        plane = plane_of(conn.request_path)
        delay_ms = delay_ms(plane, cfg)

        if delay_ms > 0 do
          # SLEEP-CLASS: SCHEDULING — the process genuinely has nothing to do
          # until the modeled network interval elapses; this IS the feature.
          Process.sleep(delay_ms)
        end

        router(opts).call(conn, [])
    end
  end

  # The wrapped router: the egress router by default, the ARM gateway when the
  # plug fronts the control-plane listener (`{LatencyPlug, router: Mod}`).
  defp router(opts), do: opts[:router] || Smalt.EgressRouter

  @doc """
  Samples the delay in ms for `plane` (first path segment or `:_`) from `cfg`.
  Two-point distribution: `p50_ms` with probability 0.99, `p99_ms` otherwise.
  """
  def delay_ms(plane, cfg) when is_map(cfg) do
    {p50, p99} = bounds(plane, cfg)
    rng = Map.get(cfg, :rng) || (&:rand.uniform/0)

    if rng.() < @tail_probability do
      p50
    else
      p99
    end
  end

  defp bounds(plane, cfg) do
    case Map.get(cfg, :planes) || %{} do
      planes when map_size(planes) > 0 ->
        case Map.get(planes, plane) do
          kw when is_list(kw) ->
            {kw[:p50_ms] || 0, kw[:p99_ms] || 0}

          _ ->
            arm_fallback(plane, cfg)
        end

      _ ->
        arm_fallback(plane, cfg)
    end
  end

  # An ARM route class with no explicit entry gets the built-in class profile;
  # everything else falls back to the top-level p50/p99 (unchanged behavior).
  defp arm_fallback(plane, cfg) do
    case Map.get(@arm_default_profile, plane) do
      kw when is_list(kw) -> {kw[:p50_ms], kw[:p99_ms]}
      _ -> {cfg[:p50_ms] || 0, cfg[:p99_ms] || 0}
    end
  end

  @doc """
  Plane key for a request path: the first path segment, or `:_` — except
  ARM-shaped paths (`/subscriptions/...`, `/providers/...`), which key on the
  control-plane route class ("deployments", "graph", "cost").
  """
  def plane_of(path) when is_binary(path) do
    case String.split(path, "/", parts: 3) do
      ["", "" | _] ->
        :_

      ["", seg | _] when seg in ["subscriptions", "providers"] ->
        arm_class(path)

      ["", plane | _] ->
        plane

      _ ->
        :_
    end
  end

  defp arm_class(path) do
    cond do
      String.contains?(path, "Microsoft.ResourceGraph") -> "graph"
      String.contains?(path, "Microsoft.CostManagement") -> "cost"
      String.contains?(path, "Microsoft.Resources/deployments") -> "deployments"
      true -> :_
    end
  end

  defp resolve do
    case Application.get_env(:smalt, :latency) do
      :off ->
        :off

      kw when is_list(kw) ->
        cfg = Map.new(kw)
        if any_delay?(cfg), do: cfg, else: :off

      _ ->
        env_cfg()
    end
  end

  defp env_cfg do
    p50 = env_int("SMALT_LATENCY_P50_MS")
    p99 = env_int("SMALT_LATENCY_P99_MS")

    if p50 + p99 > 0 do
      %{p50_ms: p50, p99_ms: p99}
    else
      :off
    end
  end

  defp env_int(name) do
    case System.get_env(name) do
      nil -> 0
      "" -> 0
      str -> String.to_integer(String.trim(str))
    end
  end

  defp any_delay?(cfg) do
    cfg[:p50_ms] not in [nil, 0] or cfg[:p99_ms] not in [nil, 0] or
      ((planes = cfg[:planes]) && map_size(planes) > 0 &&
         Enum.any?(planes, fn {_p, kw} -> kw[:p50_ms] not in [nil, 0] end))
  end
end


defmodule Smalt.Egress.ThrottlePlug do
  @moduledoc """
  MOONSHOT lane 9 (throttling realism): token-bucket throttling per egress
  plane, config-gated DEFAULT-OFF.

  With no `:smalt, :throttle` entry (or `rate: nil` / `burst: nil`) the plug
  short-circuits at the top of the egress chain — no bucket math, requests
  pass through byte-identical (same posture as the APIM plane: config-driven,
  default-off). Rate/burst come from config or the SMALT_THROTTLE_RATE /
  SMALT_THROTTLE_BURST environment variables (config wins).

  When enabled, each plane bucket starts with `burst` tokens and refills at
  `rate` tokens/second. On exhaustion the plug answers the REAL-Azure 429 for
  that plane with a `retry-after` header — one typed shape per plane, from
  the existing route modules' error faces:

    * `:sb` (Event Hubs /topics plane) — the EventHubs REST JSON envelope
      `{"error":{"code":"ServerBusy",...}}`, same shape as
      `Smalt.Egress.EventHubsRestRoutes`' send_error.
    * `:storage` (blob/queue/file/table splat) — the Azure Storage XML
      `<Error><Code>ServerBusy</Code>...` envelope.
    * `:cosmos` (`/dbs` plane) — the Cosmos JSON envelope with the real
      "Request rate is large" message face.
    * every other plane — the generic JSON `{"error":{"code":...}}` face.

  Bucket state rides a dedicated public ETS table keyed by {plane, key}
  (key = first path segment — namespace granularity is not addressable at
  this plug position, so per-plane is the law). Reads and writes race under
  concurrency at the milli-token level; the gate is a realism throttle, not a
  billing ledger, so last-write-wins admission is the accepted posture.

  The clock is injectable (`config :smalt, :throttle_clock, Mod` with
  `Mod.now_ms/0`) for deterministic refill in tests; default wall clock.
  """

  @table :smalt_throttle_buckets

  import Plug.Conn

  alias Smalt.DataPlane.BlobService

  def init(opts), do: opts

  def call(conn, _opts) do
    case conf() do
      :off -> conn
      {rate, burst} -> check(conn, plane_of(conn), rate, burst)
    end
  end

  # -- config ------------------------------------------------------------------

  defp conf do
    case Application.get_env(:smalt, :throttle) do
      c when is_list(c) -> resolve(c)
      _ -> :off
    end
  end

  defp resolve(c) do
    rate = conf_int(c[:rate], "SMALT_THROTTLE_RATE")
    burst = conf_int(c[:burst], "SMALT_THROTTLE_BURST")

    if is_integer(rate) and rate > 0 and is_integer(burst) and burst > 0 do
      {rate, burst}
    else
      :off
    end
  end

  defp conf_int(nil, env), do: parse_int(System.get_env(env))
  defp conf_int(v, _env) when is_integer(v), do: v
  defp conf_int(_, _), do: nil

  defp parse_int(nil), do: nil

  defp parse_int(s) when is_binary(s) do
    case Integer.parse(s) do
      {n, ""} -> n
      _ -> nil
    end
  end

  # -- the gate ------------------------------------------------------------------

  defp check(conn, plane, rate, burst) do
    {allowed, retry_after_s} = take_token(plane, bucket_key(conn), rate, burst, now_ms())

    if allowed do
      conn
    else
      refuse(conn, plane, retry_after_s)
    end
  end

  # -- token bucket (ETS, {plane, key} -> {milli_tokens, last_ms}) ----------------
  # Tokens are tracked in milli-units so the refill is integer math:
  # refill_milli = (now_ms - last_ms) * rate  (rate tokens/s = rate milli/ms).

  @doc """
  Takes one token from the {plane, key} bucket at wall-time `now_ms`.
  Returns `{true, 0}` on admission, `{false, retry_after_seconds}` on
  exhaustion. Public so the court drives the bucket directly with a fixed
  clock (deterministic refill, never a sleep).
  """
  def take_token(plane, key, rate, burst, now_ms) do
    :ok = ensure_table!()

    burst_milli = burst * 1000

    # Bucket cap: a request-controlled key that has no bucket yet, arriving
    # when the table is at cap, collapses into one `:other` bucket per plane.
    {k, existing} =
      case :ets.lookup(@table, {plane, key}) do
        [row] ->
          {{plane, key}, [row]}

        [] ->
          if :ets.info(@table, :size) >= bucket_cap() do
            {{plane, :other}, :ets.lookup(@table, {plane, :other})}
          else
            {{plane, key}, []}
          end
      end

    {tokens, last} =
      case existing do
        [{_, t, l}] -> {t, l}
        [] -> {burst_milli, now_ms}
      end

    refilled = min(tokens + max(0, (now_ms - last) * rate), burst_milli)

    if refilled >= 1000 do
      :ets.insert(@table, {k, refilled - 1000, now_ms})
      {true, 0}
    else
      :ets.insert(@table, {k, refilled, now_ms})
      # `refilled` milli-tokens accumulate at `rate` milli/ms; the wait to a
      # full token is refilled-deficit / rate ms, floored at 1 whole second
      # (retry-after is whole seconds on the wire).
      need = 1000 - refilled
      {false, max(1, div(need, rate * 1000) + 1)}
    end
  end

  defp bucket_cap do
    case Application.get_env(:smalt, :throttle_bucket_cap, 10_000) do
      n when is_integer(n) and n > 0 -> n
      _ -> 10_000
    end
  end

  # -- clock ---------------------------------------------------------------------

  defp now_ms do
    case Application.get_env(:smalt, :throttle_clock) do
      nil -> System.system_time(:millisecond)
      mod -> mod.now_ms()
    end
  end

  # -- plane classification --------------------------------------------------------

  # Per-plane (namespace is not addressable at this plug position — the first
  # path segment is the finest key available before dispatch).
  defp plane_of(conn) do
    case conn.path_info do
      ["dbs" | _] -> :cosmos
      [seg | _] when seg in ["keys", "secrets", "certificates", "kv"] -> :kv
      ["topics" | _] -> :sb
      ["attest" | _] -> :attest
      # AZURE-FIDELITY lane 18: ARM control-plane route classes — the first
      # segment is always "subscriptions"/"providers" there, so classification
      # is by provider namespace in the full path.
      ["subscriptions" | _] -> arm_plane(conn.request_path)
      ["providers" | _] -> arm_plane(conn.request_path)
      _ -> :storage
    end
  end

  # ARM route classes; unclassified ARM shapes get :arm (generic face).
  # Note: bucket key stays the first path segment ("subscriptions"), so all
  # subscription-scoped ARM calls of one class share the class bucket — the
  # finest granularity available before dispatch.
  defp arm_plane(path) do
    cond do
      String.contains?(path, "Microsoft.ResourceGraph") -> :graph
      String.contains?(path, "Microsoft.CostManagement") -> :cost
      String.contains?(path, "Microsoft.Resources/deployments") -> :deployments
      true -> :arm
    end
  end

  defp bucket_key(conn) do
    case conn.path_info do
      [seg | _] -> seg
      [] -> ""
    end
  end

  # -- refusal faces (one typed shape per plane, from the route modules) ----------

  defp refuse(conn, plane, retry_after_s) do
    conn
    |> put_resp_header("retry-after", Integer.to_string(retry_after_s))
    |> plane_refusal(plane)
    |> halt()
  end

  # :storage gets the Azure Storage XML <Error> envelope — the same face
  # Smalt.EgressRouter.send_file_error/4 renders for storage-plane errors.
  defp plane_refusal(conn, :storage) do
    conn
    |> put_resp_content_type("application/xml")
    |> send_resp(
      429,
      ~s(<?xml version="1.0" encoding="utf-8"?><Error><Code>) <>
        BlobService.xml_escape("ServerBusy") <>
        "</Code><Message>" <>
        BlobService.xml_escape("The server is busy. Retry later (throttled).") <>
        "</Message></Error>"
    )
  end

  # :cosmos gets the real Cosmos 429 face (code 429, "Request rate is large").
  defp plane_refusal(conn, :cosmos) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(
      429,
      Jason.encode!(%{
        "code" => 429,
        "message" =>
          "Message: {\"errors\":[{\"severity\":\"Error\",\"code\":\"429\"," <>
            "\"message\":\"Request rate is large. More Request Charge may be available later.\"}]}"
      })
    )
  end

  # :sb gets the EventHubs REST JSON error envelope (ServerBusy), the same
  # shape Smalt.Egress.EventHubsRestRoutes.send_error/4 renders.
  defp plane_refusal(conn, :sb) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(
      429,
      Jason.encode!(%{
        "error" => %{
          "code" => "ServerBusy",
          "message" => "publish throttled: token bucket exhausted"
        }
      })
    )
  end

  # ARM control-plane classes get the real ARM 429 envelope (same shape the
  # ArmGateway.Router fixed-window throttle renders).
  defp plane_refusal(conn, p) when p in [:deployments, :graph, :cost, :arm] do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(
      429,
      Jason.encode!(%{
        "error" => %{
          "code" => "TooManyRequests",
          "message" =>
            "The request was throttled (ARM control-plane #{p} plane). " <>
              "Retry after the period specified in the retry-after response header."
        }
      })
    )
  end

  # :kv / :attest / unknown planes get the generic router JSON error face.
  defp plane_refusal(conn, _other) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(
      429,
      Jason.encode!(%{"error" => %{"code" => "ServerBusy", "message" => "throttled"}})
    )
  end

  # -- lifecycle -------------------------------------------------------------------

  @doc "Ensures the bucket table exists. Idempotent."
  def ensure_table! do
    if :ets.whereis(@table) == :undefined do
      opts = [:named_table, :public, :set, {:read_concurrency, true}, {:write_concurrency, true}]
      opts =
        case Process.whereis(:init) do
          nil -> opts
          pid -> [{:heir, pid, []} | opts]
        end

      try do
        :ets.new(@table, opts)
      rescue
        ArgumentError -> :ok
      end
    end

    :ok
  end

  @doc "Drops all bucket state (courts start from a clean bucket)."
  def reset! do
    ensure_table!()
    :ets.delete_all_objects(@table)
    :ok
  end
end

