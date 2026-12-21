defmodule Smalt.Aoq.WorkerPool do
  @moduledoc """
  Fixed pool of stateless frame workers (spec sections 1.1/1.2, LANE-11).

  The pool is a plain one_for_one Supervisor that pre-spawns `:workers`
  GenServer-free worker processes at boot (static children — readiness is
  structural, never a clock). Workers are stateless: all durable AoQ state
  lives in `:atomics`/`:persistent_term`, so a worker crash is a restart.

  Dispatch: `submit/1` hands a frame to one registered worker, chosen by
  an :atomics round-robin counter (`add_get` only - the section-6
  single-writer op-class law). Workers pull from their own mailbox; the
  pool process is never on the data path.
  """

  use Supervisor

  @doc false
  @dispatch_key {__MODULE__, :dispatch}

  def start_link(cfg) do
    Supervisor.start_link(__MODULE__, cfg, name: __MODULE__)
  end

  @impl true
  def init(cfg) do
    count = Keyword.fetch!(cfg, :workers)

    # Section-6 layout: dispatch round-robin + seq lease counter, u64,
    # add_get-only, owned here but addressed by index from any worker.
    dispatch = :atomics.new(1, signed: false)
    seq = :atomics.new(1, signed: false)
    :persistent_term.put(@dispatch_key, {count, dispatch, seq})

    children = Enum.map(0..(count - 1), &Smalt.Aoq.Worker.child_spec(&1))
    Supervisor.init(children, strategy: :one_for_one)
  end

  @doc """
  Push a frame at the pool. Picks a worker round-robin via :atomics and
  hands off the binary - the only synchronous hop on the ingest path
  (spec section 1.3). Returns {:ok, lease} where lease is the frame's seq.
  """
  @spec submit(binary) :: {:ok, non_neg_integer} | {:error, term}
  def submit(frame) when is_binary(frame) do
    case :persistent_term.get(@dispatch_key, nil) do
      nil ->
        {:error, :pool_down}

      {count, dispatch, seq} when count > 0 ->
        idx = :atomics.add_get(dispatch, 1, 1)
        send(Smalt.Aoq.Worker.via(idx, count), {:aoq_frame, frame})
        {:ok, :atomics.add_get(seq, 1, 1)}

      _ ->
        {:error, :pool_empty}
    end
  end

  @doc "Number of live workers (real observable, used by readiness polls)."
  @spec live_workers() :: non_neg_integer
  def live_workers do
    case :persistent_term.get(@dispatch_key, nil) do
      {count, _, _} when count > 0 ->
        Enum.count(0..(count - 1), fn i ->
          is_pid(Process.whereis(Smalt.Aoq.Worker.registered(i)))
        end)

      _ ->
        0
    end
  end
end

defmodule Smalt.Aoq.Worker do
  @moduledoc """
  One stateless frame worker (spec §1.1): a plain GenServer-free process
  that pulls frames off its mailbox, parses through the NIF seam
  (behaviour — the real NIF plugs in via LANE-02 without rework), and
  drops the result. Owns nothing; a crash is a supervisor restart.

  Process isolation (C4 hardening):

  - Spawned with `message_queue_data: :off_heap` so a backed-up mailbox
    lives outside the heap the `max_heap_size` budget measures; the
    tradeoff is slightly slower message delivery vs. heap-budget integrity.
  - Spawned with `max_heap_size: %{size: @max_heap_words, kill: true,
    error_logger: true}` — a runaway frame allocation kills the worker
    (supervisor restart) instead of leaking into the VM. Enforcement is
    GC-gated, so the loop carries a 30 s `receive` timeout heartbeat that
    runs `:erlang.garbage_collect/0` then recurses: the zero-alloc idle
    loop would otherwise never GC and the budget would never be checked.
  - No hibernation: the idle loop allocates nothing, so there is no heap
    to reclaim — hibernation would only add copy churn.

  The heartbeat timeout is a maintenance step, not coordination
  (`# SLEEP-CLASS: POLL-STEP` — receive-after GC heartbeat; the runtime
  schedules the process away for the interval, per the no-sleep doctrine).
  """

  @doc false
  def child_spec(index) do
    %{
      id: {__MODULE__, index},
      start: {__MODULE__, :start_link, [index]},
      restart: :permanent,
      type: :worker
    }
  end

  # 2_097_152 words = 16 MiB on 64-bit (8 bytes/word) heap budget per worker.
  @max_heap_words 2_097_152

  @doc false
  def max_heap_words, do: @max_heap_words

  def start_link(index) do
    # C4 + SLA unblock (L20 mid-flight edit disclosed in l20 receipt; fixed
    # forward here per compile-freeze SLA): Elixir has no 4-arity spawn_link,
    # so the isolation opts ride :erlang.spawn_opt/2 (atomic at spawn —
    # preferred over post-spawn process_flag, which leaves a window).
    pid =
      :erlang.spawn_opt(
        fn -> loop(index) end,
        [
          # :link binds the worker to its pool supervisor at spawn (LANE-11:
          # without it a killed worker is never restarted — spawn_opt/2 does
          # not link by default, unlike spawn_link).
          :link,
          {:message_queue_data, :off_heap},
          {:max_heap_size, %{size: @max_heap_words, kill: true, error_logger: true}}
        ]
      )

    Process.register(pid, registered(index))
    {:ok, pid}
  end

  @doc "Registered name for worker slot `index`."
  def registered(index), do: :"#{__MODULE__}.#{index}"

  @doc "Resolve the worker for round-robin slot `idx mod count` by name."
  def via(idx, count), do: registered(rem(idx, count))

  @doc false
  def loop(index) do
    Process.flag(:trap_exit, true)
    loop(index, [])
  end

  # L9 cross-lane attach (disclosed per both-receipt law): the parse-discard
  # arm became a micro-batch admission accumulate/dispatch. The cap is
  # Admission.batch_max/0 (32); dead-letter on refusal is handled INSIDE
  # admit_batch (Tables record + [:smalt, :aoq, :admission, :refused]
  # telemetry) — the worker only accumulates and dispatches.
  defp loop(index, pending) do
    case length(pending) >= Smalt.Aoq.Admission.batch_max() do
      true ->
        Smalt.Aoq.Admission.admit_batch(:lists.reverse(pending))
        loop(index, [])

      false ->
        receive do
          {:aoq_frame, frame} ->
            loop(index, [frame | pending])

          :stop ->
            # Drain the tail batch before stopping (refusals are dead-lettered
            # inside admit_batch, never dropped silently here).
            case :lists.reverse(pending) do
              [] -> :ok
              batch -> Smalt.Aoq.Admission.admit_batch(batch)
            end

          {:EXIT, _from, _reason} ->
            case :lists.reverse(pending) do
              [] -> :ok
              batch -> Smalt.Aoq.Admission.admit_batch(batch)
            end
        after
          # SLEEP-CLASS: POLL-STEP — GC heartbeat, not coordination. max_heap_size
          # enforcement is GC-gated and the idle zero-alloc loop never GCs on its
          # own; this 30 s timeout forces a collection then recurses. The runtime
          # owns the interval; the process has genuinely nothing to do until a
          # frame or the heartbeat arrives.
          30_000 ->
            :erlang.garbage_collect()
            case :lists.reverse(pending) do
              [] -> loop(index, [])
              batch ->
                Smalt.Aoq.Admission.admit_batch(batch)
                loop(index, [])
            end
        end
    end
  end
end
