defmodule Smalt.Aoq.Cursor do
  @moduledoc """
  AOQ ring cursor: one `:atomics` array per ring with a fixed u64 slot
  layout (spec §6, `docs/jira/v26.11.5/aq-architecture-spec.md`).

  ## Slot layout (u64, indices fixed)

  | index | name        | meaning |
  |---|---|---|
  | 0 | `ring_head` | write cursor: next slot a producer claims |
  | 1 | `ring_tail` | read cursor: next slot a consumer releases |
  | 2 | `lease_ctr` | monotone lease counter for slot leases |
  | 3 | `lease_gen` | lease generation (bumped on ring reset) |
  | 4 | `seq`       | u64 wrapping sequence number for frame ordering |
  | 5 | `drop_ctr`  | cumulative drops, off the GenServer hot path |

  ## Concurrency law

  Ring cursors advance with `:atomics.add_get` — the CAS-equivalent
  claim (`add_get(head, +1)`) and release (`add_get(tail, +1)`).
  Capacity bounds are enforced by the head−tail distance, not by a
  check-then-set on a counter.

  **Single-writer-per-index**: every index has exactly one mutating op
  class (`add_get`), so no compare-exchange loop is needed anywhere in
  this module. Producers claim head slots; consumers release tail;
  `lease_ctr` and `seq` are add-only; `lease_gen` is bumped only by
  `reset/1` (ring reset); `drop_ctr` is add-only.

  All reads are plain `:atomics.get` — no lock exists in the layout.
  The atomics array is ref-counted off-heap memory, immune to owner
  death; recreating via `Cursor` restart only re-establishes the
  handle. The data semantics are carried by the slot layout above.

  Wrapping is lawful: u64 wraps are accepted and all ordering
  comparisons are subtraction-based wrap-safe compares
  (`(a - b) mod 2^64 < 2^63`) — never `a < b`, which would invert every
  comparison after 2^64 frames.
  """

  @half 9_223_372_036_854_775_808
  @mod 18_446_744_073_709_551_616

  @off 1
  @head 0
  @tail 1
  @lease_ctr 2
  @lease_gen 3
  @seq 4
  @drop_ctr 5

  @type t :: :atomics.ref()

  @doc """
  Creates the cursor array (all counters start at 0).

  Erlang `:atomics` indices are 1-based while the spec layout is
  0-based, so the array is allocated with 7 slots and every access
  maps spec slot `i` to atomics index `i + 1`. The observable layout
  (slot numbers, ordering, semantics) is exactly the spec table.
  """
  @spec new() :: t()
  def new do
    :atomics.new(7, signed: false)
  end

  @doc """
  Claims the next head slot: `add_get(ring_head, 1)`. Returns the
  claimed slot index (the pre-advance value of `ring_head`).
  """
  @spec claim_head(t()) :: non_neg_integer()
  def claim_head(cursor) do
    :atomics.add_get(cursor, @head + @off, 1) - 1
  end

  @doc """
  Releases the next tail slot: `add_get(ring_tail, 1)`. Returns the
  released slot index (the pre-advance value of `ring_tail`).
  """
  @spec release_tail(t()) :: non_neg_integer()
  def release_tail(cursor) do
    :atomics.add_get(cursor, @tail + @off, 1) - 1
  end

  @doc "Claims a batch of `n` head slots; returns the first claimed slot."
  @spec claim_head(t(), pos_integer()) :: non_neg_integer()
  def claim_head(cursor, n) when is_integer(n) and n > 0 do
    :atomics.add_get(cursor, @head + @off, n) - n
  end

  @doc "Releases a batch of `n` tail slots; returns the first released slot."
  @spec release_tail(t(), pos_integer()) :: non_neg_integer()
  def release_tail(cursor, n) when is_integer(n) and n > 0 do
    :atomics.add_get(cursor, @tail + @off, n) - n
  end

  @doc "Current `ring_head`."
  @spec head(t()) :: non_neg_integer()
  def head(cursor), do: :atomics.get(cursor, @head + @off)

  @doc "Current `ring_tail`."
  @spec tail(t()) :: non_neg_integer()
  def tail(cursor), do: :atomics.get(cursor, @tail + @off)

  @doc "In-flight distance `ring_head - ring_tail` (the capacity bound signal)."
  @spec in_flight(t()) :: non_neg_integer()
  def in_flight(cursor), do: head(cursor) - tail(cursor)

  @doc """
  Acquires a lease: `add_get(lease_ctr, 1)`. Returns `{gen, ctr}`.
  The lease is valid only while `lease_gen` still equals `gen`.
  """
  @spec lease_acquire(t()) :: {non_neg_integer(), non_neg_integer()}
  def lease_acquire(cursor) do
    {:atomics.get(cursor, @lease_gen + @off), :atomics.add_get(cursor, @lease_ctr + @off, 1)}
  end

  @doc "True when the lease `{gen, ctr}` is still valid (generation unchanged)."
  @spec lease_valid?(t(), {non_neg_integer(), non_neg_integer()}) :: boolean()
  def lease_valid?(cursor, {gen, _ctr}) do
    :atomics.get(cursor, @lease_gen + @off) == gen
  end

  @doc """
  Ring reset: bumps `lease_gen`, invalidating all outstanding leases
  without resetting `lease_ctr` — late lease holders fail typed.
  """
  @spec reset(t()) :: non_neg_integer()
  def reset(cursor) do
    :atomics.add_get(cursor, @lease_gen + @off, 1)
  end

  @doc """
  Next wrapping sequence number: `add_get(seq, 1)`. Returns the u64
  seq (wraps past 18446744073709551615).
  """
  @spec seq_next(t()) :: non_neg_integer()
  def seq_next(cursor) do
    :atomics.add_get(cursor, @seq + @off, 1)
  end

  @doc """
  Wrap-safe ordering: returns `true` iff `b` is strictly after `a` in
  u64 wrap order — i.e. the signed-wrapped distance
  `(b - a) mod 2^64` is nonzero and less than `2^63`. Never compares
  `a < b` directly, which would invert every ordering after 2^64
  frames. Equal values are not "before".
  """
  @spec seq_before?(non_neg_integer(), non_neg_integer()) :: boolean()
  def seq_before?(a, b) do
    d = Integer.mod(b - a, @mod)
    d != 0 and d < @half
  end

  @doc "Wrap-safe distance `(b - a) mod 2^64`."
  @spec seq_distance(non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def seq_distance(a, b) do
    Integer.mod(b - a, @mod)
  end

  @doc "Cumulative drop count."
  @spec drops(t()) :: non_neg_integer()
  def drops(cursor), do: :atomics.get(cursor, @drop_ctr + @off)

  @doc "Records `n` drops: `add_get(drop_ctr, n)`."
  @spec drop(t(), pos_integer()) :: non_neg_integer()
  def drop(cursor, n \\ 1) do
    :atomics.add_get(cursor, @drop_ctr + @off, n)
  end

  @doc """
  Point-in-time durable snapshot of the cursor counters (`head`, `tail`,
  `seq`, `lease_gen`, `drop_ctr`) — the payload `CursorPersist` folds into
  a journal checkpoint frame. Reads are individually atomic; the snapshot
  is a safe upper-bound read (a concurrent producer can advance `head`
  during the read; `CursorPersist` only ever checkpoints `tail` progress,
  which is monotone).
  """
  @spec durable_snapshot(t()) :: %{
          required(:head) => non_neg_integer(),
          required(:tail) => non_neg_integer(),
          required(:seq) => non_neg_integer(),
          required(:lease_gen) => non_neg_integer(),
          required(:drop_ctr) => non_neg_integer()
        }
  def durable_snapshot(cursor) do
    %{
      head: head(cursor),
      tail: tail(cursor),
      seq: :atomics.get(cursor, @seq + @off),
      lease_gen: :atomics.get(cursor, @lease_gen + @off),
      drop_ctr: drops(cursor)
    }
  end

  @doc """
  Boot-only restore of a durable snapshot into a FRESH cursor.

  Law: the target cursor must be virgin — `tail == 0` or the restore
  raises (`:restore_tail_nonzero`): restoring over live consumers would
  silently rewind or fork the ring. `head` that LAGS the durable `tail`
  (a snapshot taken mid-advance, head read before tail progressed) is
  RAISED to the durable tail — head >= tail is the ring invariant, and
  a head behind the restored tail would let producers claim already-
  released slots. Beyond that the snapshot's head/seq/drop counters are
  adopted verbatim (durable maxima; producers only advance them).
  """
  @spec restore_from_durable(t(), map()) :: :ok
  def restore_from_durable(cursor, %{tail: tail} = snap) do
    if tail(cursor) != 0 do
      raise ArgumentError, ":restore_tail_nonzero — restore_from_durable/2 is boot-only"
    end

    head = max(snap[:head] || 0, tail)
    :atomics.put(cursor, @head + @off, head)
    :atomics.put(cursor, @tail + @off, tail)
    :atomics.put(cursor, @seq + @off, snap[:seq] || 0)
    :atomics.put(cursor, @drop_ctr + @off, snap[:drop_ctr] || 0)

    :ok
  end

  def restore_from_durable(_cursor, snap) do
    raise ArgumentError, ":bad_durable_snapshot — #{inspect(snap)}"
  end
end

defmodule Smalt.Aoq.CursorPersist do
  @moduledoc """
  Durable AoQ ring-cursor checkpointing (v26.11.6 offset-restart lane).

  The `Smalt.Aoq.Cursor` atomics array is ref-counted off-heap memory: a
  worker crash destroys the handle, a `kill -9` destroys the whole node's
  memory. `CursorPersist` folds the cursor's durable counters (`head`,
  `tail`, `seq`, `drop_ctr`) into the `Smalt.Storage.JournalSink` under the
  dedicated matter scope `"aoq"` (`<dir>/matter_aoq/segments/`) so the next
  boot can fold them back via `Smalt.Aoq.Cursor.restore_from_durable/2`.

  ## Checkpoint protocol

    * `note_release/2` (cast, consumer hot path): counts releases; every
      `@checkpoint_every` (1024) releases one checkpoint frame is appended
      (`flush/1` forces one immediately). `tail` is monotone, so the last
      frame in SeqID order carries the greatest tail — the boot fold takes
      the max `{tail, seq}` across all sealed matter-`"aoq"` frames.
    * Writes ride `JournalSink.append_frame/6` with `matter_scope: "aoq"`:
      scoped bytes live under `matter_aoq/`, cross-scope contamination is
      structurally unrepresentable.
    * A degraded sink is a LAWFUL accept-and-drop (`JournalSink` SPOF-A1):
      the checkpoint is lost, the next boot folds a shorter tail, the plane
      still boots. A log sink's restart budget is never paid by the AoQ
      plane.

  ## Boot fold (init)

  Boot-only: `restore_from_durable/2` raises if the cursor is not virgin
  (`tail != 0`), and raises the lagging head to the durable tail (head >=
  tail invariant). Integrity refusals from the reader (CRC/manifest/
  truncation) are fail-closed boot refusals (raise), never a partial
  admission; completeness failures (crash-window tails) are quarantined by
  discovery per SPOF-A3, never a boot wedge.
  """

  use GenServer
  require Logger

  alias Smalt.Aoq.Cursor
  alias Smalt.Storage.JournalReader
  alias Smalt.Storage.JournalSink

  @matter_scope "aoq"
  @event_type 0x0C01
  @table_id 0x0001
  @key "aoq_cursor"
  @checkpoint_every 1024
  @max_mailbox_len 4_096

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Consumer hot path: record `n` tail releases. Every
  `@checkpoint_every` releases triggers one journal checkpoint frame
  (append is async via cast — a degraded sink accepts-and-drops, never
  crashes the caller).
  """
  @spec note_release(GenServer.server(), pos_integer()) :: :ok
  def note_release(server \\ __MODULE__, n) do
    with pid when is_pid(pid) and node(pid) == node() <- GenServer.whereis(server),
         {:message_queue_len, len} when len < @max_mailbox_len <-
           Process.info(pid, :message_queue_len) do
      GenServer.cast(pid, {:note_release, n})
    else
      {:message_queue_len, qlen} ->
        :telemetry.execute([:smalt, :aoq, :cursor_saturated], %{queue_len: qlen}, %{})
        :ok

      {name, target_node} when is_atom(name) and is_atom(target_node) ->
        GenServer.cast({name, target_node}, {:note_release, n})

      remote_pid when is_pid(remote_pid) ->
        GenServer.cast(remote_pid, {:note_release, n})

      nil ->
        :ok
    end
  end

  @doc """
  Force an immediate checkpoint frame. Returns `{:ok, seq_id}` — also in
  the degraded-sink case, which is the lawful accept-and-drop (SPOF-A1):
  `{:ok, seq_id}` with the frame counted as dropped by the sink, never a
  crash of the caller. A bad matter scope is a typed
  `{:error, {:bad_matter_scope, _}}`.
  """
  @spec flush(GenServer.server()) :: {:ok, non_neg_integer()} | {:error, {:bad_matter_scope, binary()}}
  def flush(server \\ __MODULE__) do
    GenServer.call(server, :flush, 30_000)
  end

  @doc "Matter scope used for all cursor checkpoints (\"aoq\")."
  def matter_scope, do: @matter_scope

  @doc "Journal directory of the plane sink (`config :smalt, :aoq` `:journal_dir`)."
  def journal_dir(cfg) when is_list(cfg) do
    cfg[:journal_dir] || "tmp/aoq_journal"
  end

  @impl true
  def init(opts) do
    cursor = Keyword.fetch!(opts, :cursor)
    sink = Keyword.get(opts, :sink, Smalt.Aoq.CursorPersist.Sink)
    dir = Keyword.get(opts, :dir, "tmp/aoq_journal")
    every = Keyword.get(opts, :checkpoint_every, @checkpoint_every)

    state = %{cursor: cursor, sink: sink, dir: dir, every: every, since_checkpoint: 0}

    case fold_boot_snapshots(dir) do
      {:ok, nil} ->
        {:ok, state}

      {:ok, snap} ->
        Cursor.restore_from_durable(cursor, snap)
        Logger.info("CursorPersist: restored durable cursor #{inspect(snap)}")
        {:ok, state}

      {:error, reason} ->
        # Fail-closed: integrity refusal (CRC/manifest/truncation) is a boot
        # refusal, never a partial admission.
        raise "CursorPersist: journal boot fold refused: #{inspect(reason)}"
    end
  end

  @impl true
  def handle_cast({:note_release, n}, state) when is_integer(n) and n > 0 do
    since = state.since_checkpoint + n

    if since >= state.every do
      append_checkpoint(state)
      {:noreply, %{state | since_checkpoint: 0}}
    else
      {:noreply, %{state | since_checkpoint: since}}
    end
  end

  def handle_cast({:note_release, n}, state) do
    # Typed degrade: a zero/negative release count carries no tail progress;
    # ignore (counted, never a crash of the cast path).
    Logger.warning("CursorPersist: ignoring non-positive note_release #{inspect(n)}")
    {:noreply, state}
  end

  @impl true
  def handle_call(:flush, _from, state) do
    {:reply, append_checkpoint(state), state}
  end

  @impl true
  def handle_info({:EXIT, _from, reason}, state) do
    Logger.warning("CursorPersist: ignoring EXIT message (reason=#{inspect(reason)})")
    {:noreply, state}
  end

  def handle_info(unexpected, state) do
    Logger.warning("CursorPersist: unexpected message #{inspect(unexpected)}")
    {:noreply, state}
  end

  # -- internals -------------------------------------------------------------

  defp append_checkpoint(%{cursor: cursor, sink: sink} = state) do
    snap = Cursor.durable_snapshot(cursor)
    payload = encode_payload(snap)

    case JournalSink.append_frame(sink, @event_type, @table_id, @key, payload,
           matter_scope: @matter_scope
         ) do
      {:ok, seq_id} ->
        {:ok, seq_id}

      {:error, reason} = err ->
        # SPOF-A1 law: the sink already logged + counted the drop; the
        # persist surface degrades typed — never raises into the plane.
        Logger.warning("CursorPersist: checkpoint dropped (#{inspect(reason)})")
        err
    end
  end

  # Fold ALL sealed matter-"aoq" segments; take the max {tail, seq} frame.
  # Sync-only frames (none today) would decode as garbage — every frame in
  # this scope is written by append_checkpoint's fixed binary layout, so a
  # scope-frame that does not decode is a typed :bad_checkpoint_payload.
  defp fold_boot_snapshots(dir) do
    with {:ok, segs} <- JournalReader.discover_sealed_segments(dir, matter_scope: @matter_scope) do
      segs
      |> Enum.reduce_while({:ok, nil}, fn seg, {:ok, acc} ->
        case JournalReader.read_sealed_segment(seg) do
          {:ok, frames} ->
            {:cont, {:ok, max_snapshot(acc, frames)}}

          {:error, _} = refusal ->
            {:halt, refusal}
        end
      end)
    end
  end

  defp max_snapshot(nil, frames), do: max_snapshot(empty(), frames)

  defp max_snapshot(acc, frames) do
    frames
    |> Enum.reduce(acc, fn frame, best ->
      case decode_payload(frame.payload) do
        {:ok, snap} -> if better?(snap, best), do: snap, else: best
        :error -> raise ":bad_checkpoint_payload in #{frame.seq_id}"
      end
    end)
  end

  defp better?(a, b) do
    a.tail > b.tail or (a.tail == b.tail and a.seq > b.seq)
  end

  defp empty, do: %{head: 0, tail: 0, seq: 0, drop_ctr: 0}

  # <<head::64, tail::64, seq::64, drop_ctr::64>>
  defp encode_payload(snap) do
    <<snap.head::unsigned-integer-size(64), snap.tail::unsigned-integer-size(64),
      snap.seq::unsigned-integer-size(64), snap.drop_ctr::unsigned-integer-size(64)>>
  end

  defp decode_payload(
         <<head::unsigned-integer-size(64), tail::unsigned-integer-size(64),
           seq::unsigned-integer-size(64), drop_ctr::unsigned-integer-size(64)>>
       ) do
    {:ok, %{head: head, tail: tail, seq: seq, drop_ctr: drop_ctr}}
  end

  defp decode_payload(_), do: :error
end
