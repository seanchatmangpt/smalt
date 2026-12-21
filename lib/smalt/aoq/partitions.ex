defmodule Smalt.Aoq.Partitions do
  @moduledoc """
  AOQ partitioned-plane ring registry (LANE-05).

  Cold-path-only GenServer: ring lifecycle (ensure/drop) and the
  `{Smalt.Aoq.Partitions, :rings}` persistent_term map
  `ring_id -> {cursor, name}`. The data path never calls the
  GenServer: `submit/2` is one persistent_term read, an atomic seq
  claim (`Cursor.seq_next/1`), and a `send/2` to the ring's registered
  worker name. The GenServer sits only on the ring-mint/drop path.

  Off-heap cursor law: the `Smalt.Aoq.Cursor` atomics array lives in
  ref-counted memory outside any process heap, so a worker crash
  destroys the handle, never the data. The restarted worker adopts the
  same cursor from the registry and the per-ring seq continues (no
  reset on crash; reset is `drop_ring/2` only).
  """

  use GenServer

  alias Smalt.Aoq.Cursor
  alias Smalt.Aoq.PartitionWorker
  alias Smalt.Aoq.PartitionSup

  @rings_key {__MODULE__, :rings}

  @doc "Starts the registry GenServer."
  def start_link(cfg) do
    GenServer.start_link(__MODULE__, cfg, name: __MODULE__)
  end

  @doc """
  Idempotent ring mint (cold path). Returns the existing registry
  entry when the ring already exists; otherwise mints the cursor,
  starts the worker under `PartitionSup` keyed by `ring_id`, and
  publishes the entry to persistent_term.
  """
  @spec ensure_ring(term, keyword) :: {:ok, {Cursor.t(), atom}} | {:error, term}
  def ensure_ring(ring_id, cfg \\ config()) when is_list(cfg) do
    case ring(ring_id) do
      {:ok, _entry} = ok ->
        ok

      :error ->
        GenServer.call(__MODULE__, {:ensure_ring, ring_id, cfg})
    end
  end

  @doc """
  Drops a ring (cold path): stops the worker, bumps the lease
  generation (`Cursor.reset/1`, so outstanding leases fail typed), and
  erases the registry entry. This is the only seq-resetting transition.
  """
  @spec drop_ring(term) :: :ok | {:error, :no_ring}
  def drop_ring(ring_id) do
    GenServer.call(__MODULE__, {:drop_ring, ring_id})
  end

  @doc """
  Hot path (one persistent_term get): claims the ring's next u64 seq
  and hands `{frame, seq}` to the ring's registered worker. Returns
  `{:error, :no_ring}` for an un-minted ring. Delivery during a
  dead-worker window is a no-op send and the seq is still consumed:
  gapful-but-monotone is the crash law the partition crash court pins.
  """
  @spec submit(binary, term) :: {:ok, non_neg_integer} | {:error, :no_ring}
  def submit(frame, ring_id) when is_binary(frame) do
    case :persistent_term.get(@rings_key, %{}) |> Map.fetch(ring_id) do
      {:ok, {cursor, name}} ->
        seq = Cursor.seq_next(cursor)

        # Resolve the registered name to a pid: send to an atom name raises
        # badarg when unregistered (dead worker window) — a dropped delivery
        # with a consumed seq is the crash law, never a crash of the caller.
        case Process.whereis(name) do
          nil -> {:ok, seq}
          pid -> send(pid, {:aoq_frame, {frame, seq}})
        end

        {:ok, seq}

      :error ->
        {:error, :no_ring}
    end
  end

  @doc "Registry lookup: `{:ok, {cursor, name}}` or `:error`."
  @spec ring(term) :: {:ok, {Cursor.t(), atom}} | :error
  def ring(ring_id) do
    :persistent_term.get(@rings_key, %{}) |> Map.fetch(ring_id)
  end

  @doc "All live ring ids."
  @spec ring_ids() :: [term]
  def ring_ids do
    :persistent_term.get(@rings_key, %{}) |> Map.keys()
  end

  @doc "AoQ plane config (`Smalt.Aoq.Supervisor.config/0` resolution)."
  @spec config() :: keyword
  def config do
    Smalt.Aoq.Supervisor.config()
  end

  # GenServer callbacks (cold path only)

  @impl true
  def init(cfg) do
    {:ok, %{sink: Keyword.get(cfg, :sink, Smalt.Aoq.PartitionSink)}}
  end

  @impl true
  def handle_call({:ensure_ring, ring_id, cfg}, _from, state) do
    case ring(ring_id) do
      {:ok, _entry} = ok ->
        {:reply, ok, state}

      :error ->
        cursor = Cursor.new()
        sink = cfg[:sink] || state.sink
        name = PartitionWorker.registered(ring_id)
        spec = PartitionWorker.child_spec({ring_id, cursor, sink})

        case DynamicSupervisor.start_child(PartitionSup, spec) do
          {:ok, _pid} ->
            entry = {cursor, name}
            rings = :persistent_term.get(@rings_key, %{})
            :persistent_term.put(@rings_key, Map.put(rings, ring_id, entry))
            {:reply, {:ok, entry}, state}

          {:error, _reason} = err ->
            {:reply, err, state}
        end
    end
  end

  @impl true
  def handle_call({:drop_ring, ring_id}, _from, state) do
    case ring(ring_id) do
      {:ok, {cursor, name}} ->
        pid = Process.whereis(name)

        if is_pid(pid) do
          DynamicSupervisor.terminate_child(PartitionSup, pid)
        end

        Cursor.reset(cursor)
        rings = :persistent_term.get(@rings_key, %{})
        :persistent_term.put(@rings_key, Map.delete(rings, ring_id))
        {:reply, :ok, state}

      :error ->
        {:reply, {:error, :no_ring}, state}
    end
  end
end

defmodule Smalt.Aoq.PartitionWorker do
  @moduledoc """
  One partition worker per ring (LANE-05): a plain GenServer-free
  process spawned with the `worker.ex` isolation profile verbatim
  (:link, off_heap MQD, max_heap_size kill budget, 30 s GC heartbeat),
  SINGLE claimant of its ring's head/tail.

  Loop: drain the mailbox into a bounded batch of `{frame, seq}`,
  batch-claim the head (`Cursor.claim_head/2`), parse through the
  `Smalt.Aoq.NifHolder` seam, `Cursor.drop/2` on parse refusal, then
  batch-release the tail (`Cursor.release_tail/2`), bringing
  `in_flight` back to 0 after every flush.

  Sink seam (L6 composes here): the worker calls `sink.deliver(ring_id,
  seq, parsed)` for every parsed frame; the default sink
  (`Smalt.Aoq.PartitionSink`) is a no-op so LANE-06's storage can mount
  via the `:sink` config key without editing this file.
  """

  # 2_097_152 words = 16 MiB heap budget per worker (worker.ex profile).
  @max_heap_words 2_097_152

  @batch 64

  alias Smalt.Aoq.Cursor

  @doc false
  def child_spec({ring_id, cursor, sink}) do
    %{
      id: ring_id,
      start: {__MODULE__, :start_link, [{ring_id, cursor, sink}]},
      restart: :permanent,
      type: :worker
    }
  end

  @doc "Registered name for ring `ring_id`."
  def registered(ring_id), do: Module.concat(Smalt.Aoq.PartitionWorker, "Ring_#{ring_id}")

  @doc false
  def start_link({ring_id, cursor, sink}) do
    # Isolation opts ride :erlang.spawn_opt/2 (atomic at spawn), same law
    # as Smalt.Aoq.Worker (Elixir has no 4-arity spawn_link).
    pid =
      :erlang.spawn_opt(
        fn -> loop(ring_id, cursor, sink) end,
        [
          :link,
          {:message_queue_data, :off_heap},
          {:max_heap_size, %{size: @max_heap_words, kill: true, error_logger: true}}
        ]
      )

    Process.register(pid, registered(ring_id))
    {:ok, pid}
  end

  # SLEEP-CLASS: POLL-STEP — GC heartbeat, not coordination. max_heap_size
  # enforcement is GC-gated and the idle zero-alloc loop never GCs on its
  # own; the 30 s receive timeout forces a collection then recurses.
  defp loop(ring_id, cursor, sink) do
    case drain([], 0) do
      [] ->
        receive do
          {:aoq_frame, pair} ->
            # First frame flushes immediately; the next drain() sweep picks
            # up whatever queued behind it (bounded micro-batch law).
            flush(ring_id, cursor, sink, [pair])
            loop(ring_id, cursor, sink)

          :stop ->
            :ok
        after
          30_000 ->
            :erlang.garbage_collect()
            loop(ring_id, cursor, sink)
        end

      batch ->
        flush(ring_id, cursor, sink, batch)
        loop(ring_id, cursor, sink)
    end
  end

  # Drain queued frames into a bounded batch (oldest first).
  defp drain(acc, n) when n < @batch do
    receive do
      {:aoq_frame, {frame, seq}} ->
        drain([{frame, seq} | acc], n + 1)
    after
      0 ->
        :lists.reverse(acc)
    end
  end

  defp drain(acc, _n), do: :lists.reverse(acc)

  defp flush(ring_id, cursor, sink, batch) do
    n = length(batch)
    _first = Cursor.claim_head(cursor, n)

    Enum.each(batch, fn {frame, seq} ->
      case Smalt.Aoq.NifHolder.parse(frame) do
        {:ok, parsed} ->
          sink.deliver(ring_id, seq, parsed)

        {:error, _reason} ->
          Cursor.drop(cursor)
      end
    end)

    Cursor.release_tail(cursor, n)
  end
end

defmodule Smalt.Aoq.PartitionSink do
  @moduledoc """
  Default no-op sink for the partition worker's sink seam (LANE-05):
  parsed frames are dropped. LANE-06 mounts real storage by passing a
  module with `deliver(ring_id, seq, parsed) :: :ok` under the `:sink`
  config key — no edit to the worker or registry files.
  """

  @callback deliver(ring_id :: term, seq :: non_neg_integer, parsed :: term) :: :ok

  @behaviour Smalt.Aoq.PartitionSink

  @impl true
  def deliver(_ring_id, _seq, _parsed), do: :ok
end

defmodule Smalt.Aoq.PartitionSup do
  @moduledoc """
  DynamicSupervisor over partition workers, one_for_one, children keyed
  by `ring_id` (LANE-05). Rings are minted at runtime via
  `Smalt.Aoq.Partitions.ensure_ring/2`; a killed worker restarts
  :permanent and adopts the same off-heap cursor from the registry, so
  the per-ring seq continues across crashes.
  """

  use DynamicSupervisor

  @doc "Starts the dynamic partition supervisor."
  def start_link(cfg) do
    DynamicSupervisor.start_link(__MODULE__, cfg, name: __MODULE__)
  end

  @impl true
  def init(_cfg) do
    DynamicSupervisor.init(strategy: :one_for_one)
  end
end
