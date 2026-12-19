defmodule Smalt.Affidavit.WasmEngine.Supervisor do
  @moduledoc """
  Additive supervised-restart envelope for `Smalt.Affidavit.WasmEngine`
  (v26.10.18 lib redesign Part 1 - zero caller-path sleeps).

  Strategy `:one_for_one`, `max_restarts: 3, max_seconds: 1`. The single
  child is the OWNER: a small GenServer that start_links the named engine
  and then monitors it (never links - a kill-hammer must not consume
  supervisor intensity). Retry classes, all in the owner's OWN mailbox:

    * `:engine_start_failed` (wasmtime NIF teardown window) - send_after
      retry at 100ms doubling capped;
    * abnormal engine death - `:DOWN` then the same own-mailbox retry
      (kill-hammer consumes zero supervisor intensity);
    * artifact-class refusals - doubling backoff capped, bounded budget
      then idle (kick-only): degrades typed, never crash-loops;
    * intentional normal stop - owner idles, no restart.

  Callers observe only typed vocabulary: `{:ok, _}` |
  `{:error, :engine_unavailable}` | `{:error, :artifact_digest_mismatch}` |
  `{:error, {:already_started, _}}` - never raise, never hang.
  """

  use Supervisor

  alias Smalt.Affidavit.WasmEngine

  @owner __MODULE__.Owner

  @doc """
  Re-arm the owner child (typed test/ops seam): stops any live engine
  (normal) so the fresh owner takes ownership, terminates the current
  owner if running, then starts a fresh owner which start_links a new
  engine generation. Returns `{:ok, owner_pid}` or a typed error.
  """
  @spec restore_owner() :: {:ok, pid()} | {:error, term()}
  def restore_owner do
    if pid = Process.whereis(WasmEngine) do
      GenServer.stop(pid, :normal)
      wait_engine_gone(50)
    end

    case Supervisor.terminate_child(__MODULE__, @owner) do
      :ok -> :ok
      {:error, :not_found} -> :ok
      {:error, other} -> {:error, other}
    end

    case Supervisor.restart_child(__MODULE__, @owner) do
      {:ok, pid} -> {:ok, pid}
      {:error, other} -> {:error, other}
    end
  end

  @doc "Typed whereis probe, no side effects."
  @spec engine_running?() :: boolean()
  def engine_running?, do: is_pid(Process.whereis(WasmEngine))

  # MINIMAL UNBLOCK FIX (compile-freeze SLA, lane b-js-harness disclosure):
  # application.ex's child spec calls start_link/1, but `use Supervisor`
  # only generates child_spec/1 — every substrate boot in the tree died with
  # {:undef, [start_link, [[]]]} before this clause existed.
  @doc "Start the named supervisor (application.ex child spec seam)."
  @spec start_link(term()) :: {:ok, pid()} | {:error, term()}
  def start_link(arg \\ :ok) do
    Supervisor.start_link(__MODULE__, arg, name: __MODULE__)
  end

  defp wait_engine_gone(0), do: :ok

  defp wait_engine_gone(tries) do
    if Process.whereis(WasmEngine) do
      # Own-mailbox pacing only: this seam runs on the caller's process, so
      # the poll is a receive-after, never Process.sleep.
      receive do
      after
        20 -> wait_engine_gone(tries - 1)
      end
    else
      :ok
    end
  end

  @impl true
  def init(_) do
    children = [
      %{id: @owner, start: {@owner, :start_link, [:ok]}, restart: :permanent}
    ]

    Supervisor.init(children, strategy: :one_for_one, max_restarts: 3, max_seconds: 1)
  end
end

defmodule Smalt.Affidavit.WasmEngine.Supervisor.Owner do
  @moduledoc false

  use GenServer

  alias Smalt.Affidavit.WasmEngine

  @name __MODULE__
  @retry_initial_ms 50
  @retry_cap_ms 5_000
  @restart_delay_ms 250
  @max_artifact_retries 5

  def start_link(:ok), do: GenServer.start_link(__MODULE__, :ok, name: @name)

  @impl true
  def init(:ok) do
    # Trap exits: the owner start_links the engine (GenServer.start_link
    # always links), so without trapping every engine kill would kill the
    # owner, consume supervisor intensity, and bypass the monitor/restart
    # design. With trapping, engine death arrives as {:EXIT, ...} in THIS
    # mailbox and the own-mailbox restart is the only retry path.
    Process.flag(:trap_exit, true)

    case attempt_start() do
      {:ok, pid} ->
        ref = Process.monitor(pid)
        {:ok, {:owned, pid, ref, 0}}

      {:passive, _pid} ->
        # already_started passthrough face: the engine was started by
        # someone else (tests, doctor fallback). The owner does not touch
        # the LIVE foreign generation (adoption guard), but it MONITORS the
        # name (monitor-by-name pins the current generation): on a normal
        # DOWN it idles (intentional stop respected); on an abnormal DOWN
        # it reclaims via the own-mailbox restart.
        ref = Process.monitor(WasmEngine)
        {:ok, {:passive, ref}}

      {:refused, err} ->
        refused_init(err)
    end
  end

  @impl true
  def handle_info(:retry_start, state) do
    case attempt_start() do
      {:ok, pid} ->
        ref = Process.monitor(pid)
        {:noreply, {:owned, pid, ref, 0}}

      {:passive, _pid} ->
        # Re-probe raced a foreign start: monitor that generation.
        ref = Process.monitor(WasmEngine)
        {:noreply, {:passive, ref}}

      {:refused, err} ->
        handle_refused(err, state)
    end
  end

  def handle_info({:engine_kick, _from}, state) do
    # Doctor seam: immediate attempt on demand; pending send_after is
    # tolerated (attempt_start re-probes whereis).
    send(self(), :retry_start)
    {:noreply, state}
  end

  # Owned engine died. Normal = intentional stop (tests, teardown): idle.
  # Abnormal = crash/kill: own-mailbox restart (supervised retry face).
  def handle_info({:DOWN, ref, :process, _pid, :normal}, {:passive, ref}) do
    {:noreply, :idle}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, {:passive, ref}) do
    # Foreign-owned generation died abnormally: the supervisor RECLAIMS
    # the engine (own-mailbox restart). Without this, a kill of a
    # worker/test-owned generation leaves the surface down forever.
    require Logger
    Logger.warning("WasmEngine owner: foreign generation died (#{inspect(reason)}); reclaiming")
    send_after_restart()
    {:noreply, {:restarting, @restart_delay_ms, 0}}
  end

  # Linked-engine death (owner-owned generation): with trap_exit, arrives
  # here instead of killing the owner.
  def handle_info({:EXIT, pid, :normal}, {:owned, pid, ref, _n}) do
    Process.demonitor(ref, [:flush])
    {:noreply, :idle}
  end

  def handle_info({:EXIT, pid, reason}, {:owned, pid, ref, _n}) do
    Process.demonitor(ref, [:flush])
    require Logger
    Logger.warning("WasmEngine owner: engine died (#{inspect(reason)}); restarting in-mailbox")
    send_after_restart()
    {:noreply, {:restarting, @restart_delay_ms, 0}}
  end

  def handle_info({:DOWN, ref, :process, pid, :normal}, {:owned, pid, ref, _n}) do
    {:noreply, :idle}
  end

  def handle_info({:DOWN, ref, :process, pid, reason}, {:owned, pid, ref, _n}) do
    # reason logged once for observability; restart is own-mailbox, not a
    # supervisor-intensity consumer (kill-hammer safe by construction).
    require Logger
    Logger.warning("WasmEngine owner: engine died (#{inspect(reason)}); restarting in-mailbox")
    send_after_restart()
    {:noreply, {:restarting, @restart_delay_ms, 0}}
  end

  # AZB-22b (ZOMBIE_BEAM, receipts/azb-22-burn-ring.md): with trap_exit the
  # supervisor delivers ITS OWN shutdown as {:EXIT, sup, :shutdown} in this
  # mailbox. The old catch-all swallowed it, so the owner never exited and
  # graceful stop of the release daemon never completed. Any EXIT that
  # reaches this clause is from the supervisor — the only other link the
  # owner has (the owned engine's EXITs are pid-guarded above; :passive and
  # :restarting states hold no link) — so the owner terminates typed.
  def handle_info({:EXIT, _sup, reason}, state) do
    {:stop, {:shutdown, reason}, state}
  end

  def handle_info(_msg, state), do: {:noreply, state}

  # -- internals -----------------------------------------------------------

  defp attempt_start do
    case WasmEngine.start_link([]) do
      {:ok, pid} -> {:ok, pid}
      {:error, {:already_started, pid}} -> {:passive, pid}
      {:error, _} = err -> {:refused, err}
    end
  end

  defp refused_init(err) do
    if engine_start_failed_class?() do
      # NIF-teardown class: brief in-mailbox spacing then a supervised
      # stop so the restart IS a supervisor-consumed retry (intensity
      # 3/1s stays the crash ceiling; the receive-after spaces attempts
      # past the NIF teardown window without a caller-path sleep).
      receive do
      after
        @restart_delay_ms -> {:stop, :engine_start_failed}
      end
    else
      # Artifact class: stay alive, retry in OWN mailbox (bounded budget).
      send_after_retry(@retry_initial_ms)
      {:ok, {:retrying, @retry_initial_ms, 1, inspect(err)}}
    end
  end

  defp handle_refused(err, state) do
    if engine_start_failed_class?() do
      # Same spacing face as init: own-mailbox receive-after before the
      # supervised stop so attempts stay spaced past the NIF window.
      receive do
      after
        @restart_delay_ms -> {:stop, :engine_start_failed, state}
      end
    else
      {last_state, n, _last_err} = normalize(state)

      if n >= @max_artifact_retries do
        # Budget exhausted: idle (kick-only) - a permanently bad artifact
        # must degrade, not loop forever.
        {:noreply, :idle}
      else
        delay = backoff(last_state)
        send_after_retry(delay)
        {:noreply, {:retrying, delay, n + 1, inspect(err)}}
      end
    end
  end

  # {:retrying, delay, n, last_err} | :idle | :passive -> {delay, n}
  defp normalize({:retrying, delay, n, _err}), do: {delay, n, nil}
  defp normalize(_other), do: {@retry_initial_ms, 0, nil}

  defp backoff(delay), do: min(delay * 2, @retry_cap_ms)

  defp engine_start_failed_class? do
    WasmEngine.last_init_refusal() == :engine_start_failed
  end

  defp send_after_retry(delay), do: Process.send_after(self(), :retry_start, delay)
  defp send_after_restart, do: Process.send_after(self(), :retry_start, @restart_delay_ms)
end

defmodule Smalt.Affidavit.Seal do
  @moduledoc """
  Receipt admission and sealing on top of the affidavit Wasm engine.

  `admit_and_seal/2` takes a dfcm-receipt-shaped map (the five R fields:
  `subject_sha`, `authority`, `consequence`, `replay`, `standing`),
  canonicalizes it to the engine wire format (JCS-style canonical JSON:
  lexicographically sorted keys, compact separators, UTF-8), and calls the
  engine's `affi_admit_and_seal` export. Sealed output is returned as
  `{:ok, %{sealed: binary, receipt: canonicalized_map}}`.

  Fail-closed contract:

    * engine module not loaded / not exported / crashes -> `{:error, :engine_unavailable}`
    * local validation failure                          -> `{:error, {:invalid_receipt, field}}`
    * engine refusal                                    -> `{:error, {:seal_refused, code}}`

  Never raises on the admission path.

  Engine contract (owned by the WasmEngine lane): the engine module exports
  `affi_admit_and_seal/1` taking the canonical JSON binary and returning
  `{:ok, sealed :: binary}` or `{:error, {:seal_refused, code}}`.
  """

  @required_fields ~w(subject_sha authority consequence replay standing)a

  require Logger

  # Engine API resolution: dynamic so this module compiles and stays
  # fail-closed before/without the WasmEngine lane's module on disk.
  @engine_module Smalt.Affidavit.WasmEngine
  @engine_export :affi_admit_and_seal

  @spec admit_and_seal(map(), keyword()) ::
          {:ok, %{sealed: binary(), receipt: map()}}
          | {:error, {:invalid_receipt, atom()}}
          | {:error, {:seal_refused, term()}}
          | {:error, :engine_unavailable}
  def admit_and_seal(receipt, opts \\ [])

  def admit_and_seal(receipt, opts) when is_map(receipt) and is_list(opts) do
    with {:ok, normalized} <- validate(receipt),
         # Lane-608 minimal unblock fix (compile-freeze SLA disclosure):
         # canonical_json/1 builds IO data; the engine export takes a binary.
         canonical = IO.iodata_to_binary(canonical_json(normalized)),
         {:ok, sealed} <- call_engine(canonical, opts) do
      {:ok, %{sealed: sealed, receipt: canonical}}
    end
  end

  def admit_and_seal(_receipt, _opts), do: {:error, {:invalid_receipt, :receipt}}

  @doc """
  JCS-style canonical JSON (RFC 8785 subset sufficient for receipt maps:
  recursively sorted object keys, compact separators, UTF-8 binaries passed
  through). Deterministic: same receipt map, same bytes, every run.
  """
  @spec canonical_json(term()) :: binary()
  def canonical_json(term)

  def canonical_json(term) when is_map(term) do
    entries =
      term
      |> Map.to_list()
      # RFC 8785 sorts on UTF-16 code units, ASCENDING; for the ASCII
      # field-name set used here this equals byte/codepoint order.
      # (W17/D1: was :desc — canonical form must sort ascending, else the
      # sealed digest disagrees with any external JCS verifier.)
      |> Enum.sort_by(fn {k, _} -> key_sort(k) end, :asc)
      |> Enum.map(fn {k, v} -> [encode_key(k), ?:, canonical_json(v)] end)

    [?{, Enum.intersperse(entries, ?,), ?}]
  end

  def canonical_json(term) when is_list(term) do
    [?[, Enum.intersperse(Enum.map(term, &canonical_json/1), ?,), ?]]
  end

  def canonical_json(term) when is_binary(term), do: [?", term, ?"]

  def canonical_json(true), do: "true"
  def canonical_json(false), do: "false"
  def canonical_json(nil), do: "null"

  def canonical_json(n) when is_integer(n), do: Integer.to_string(n)

  def canonical_json(n) when is_float(n),
    do: :erlang.float_to_binary(n, [:compact, decimals: 10])

  defp encode_key(k) when is_atom(k), do: [?", Atom.to_string(k), ?"]
  defp encode_key(k) when is_binary(k), do: [?", k, ?"]

  defp key_sort(k) when is_atom(k), do: Atom.to_string(k)
  defp key_sort(k) when is_binary(k), do: k

  # -- engine call ----------------------------------------------------------

  defp call_engine(canonical, opts) do
    if engine_exported?() do
      call_export(canonical, opts)
    else
      {:error, :engine_unavailable}
    end
  end

  defp engine_exported? do
    match?({:module, @engine_module}, Code.ensure_loaded(@engine_module)) and
      function_exported?(@engine_module, @engine_export, 1)
  end

  # JA-R1 (V3): the fail-closed envelope is unchanged, but the crash/exit/
  # throw is no longer silent — every engine-down refusal that reaches the
  # caller is operator-visible (the module-not-loaded case at call_engine/2
  # stays quiet: it is steady state before the WasmEngine lane lands).
  defp call_export(canonical, opts) do
    canonical
    |> @engine_module.affi_admit_and_seal()
    |> seal_result(opts)
  rescue
    e ->
      Logger.error("affidavit seal: engine crash -> :engine_unavailable (#{inspect(e.__struct__)})")

      {:error, :engine_unavailable}
  catch
    :exit, reason ->
      Logger.error(
        "affidavit seal: engine exit -> :engine_unavailable (#{inspect(Smalt.SafeLog.reason_class(reason))})"
      )

      {:error, :engine_unavailable}

    :throw, reason ->
      Logger.error(
        "affidavit seal: engine throw -> :engine_unavailable (#{inspect(Smalt.SafeLog.reason_class(reason))})"
      )

      {:error, :engine_unavailable}
  end

  defp seal_result({:ok, sealed}, _opts) when is_binary(sealed), do: {:ok, sealed}

  defp seal_result({:ok, %{} = sealed_map}, opts) do
    # Engine may return a structured sealed envelope; extract per opts.
    key = Keyword.get(opts, :envelope_key, :sealed)

    case Map.fetch(sealed_map, key) do
      {:ok, sealed} when is_binary(sealed) -> {:ok, sealed}
      _ -> {:error, {:seal_refused, :malformed_sealed_output}}
    end
  end

  defp seal_result({:error, {:seal_refused, code}}, _opts), do: {:error, {:seal_refused, code}}

  # Engine-down passthrough: keep the typed :engine_unavailable refusal
  # verbatim instead of re-wrapping it as a seal refusal.
  defp seal_result({:error, :engine_unavailable}, _opts), do: {:error, :engine_unavailable}


  defp seal_result(other, _opts), do: {:error, {:seal_refused, {:malformed_engine_return, other}}}

  # Lane-606 minimal unblock fix (compile-freeze SLA disclosure): validate/1
  # was referenced but not defined by the WasmEngine lane's in-flight file.
  # Minimal presence-check of the five R fields per @required_fields.
  defp validate(receipt) when is_map(receipt) do
    case Enum.find(@required_fields, &is_nil(Map.get(receipt, &1))) do
      nil -> {:ok, receipt}
      field -> {:error, {:invalid_receipt, field}}
    end
  end

end
