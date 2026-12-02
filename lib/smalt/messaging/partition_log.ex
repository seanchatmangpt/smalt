defmodule Smalt.Messaging.PartitionLog do
  @moduledoc """
  v26.11.6 L6 — shared partition-log engine: the AZ-1
  `Smalt.Messaging.Kafka.Log` engine extracted VERBATIM and parameterized.

  One named GenServer per face, all faces over ONE shared ETS instance
  (the kafka literal tables `:smalt_kafka_batches` / `:smalt_kafka_next`) —
  face isolation is BY TOPIC (kafka default topic vs. the AoQ topic,
  config `:smalt, :aoq_log_topic`, default `"aoq"`). The single-writer law
  (journal-ok → ETS → fan-out ordering, serialized through the named
  GenServer) is preserved exactly.

  Instance opts (seams):

  - `:tables` — keyword `batches:` / `next:` (kafka literal names by
    default; the AoQ instance shares them).
  - `:sink` — journal sink name (kafka: `Smalt.Messaging.Kafka.Sink`;
    AoQ: `Smalt.Aoq.LogSink`).
  - `:event_type` — the instance's journal event_type (kafka `0x4B46` "KF"
    unchanged; AoQ `0x414F` "AO"); produce calls carry event_type per call,
    replay filters on the instance's.
  - `:fan_out` MFA — kafka: the moved `fan_out_eh/3` (EH partition
    receivers; the EH prose lives on the wrapper); AoQ: `nil` (no fan-out).
  - `:guard` MFA — kafka: the old `sieve/1` (Sync.Guard chain,
    `:kafka_guard || :sync_guard`); AoQ: `nil` (ungated).
  - `:parser` MFA — kafka: `{Smalt.Messaging.Kafka.Records, :parse_verified, []}`
    (fused count+parse admission); AoQ: `{:Smalt.Aoq.Storage, :passthrough_parser, []}`
    (`{:ok, 1, [payload]}` — one record per append).
  - `:dir` / `:log_prefix` / `:label` — journal dir, boot-log prefix,
    process label.

  Store-shape law (generic, dispatches on the bytes): a kafka-batch-shaped
  input keeps the AZ-1 store framing verbatim (`{offset, size}` wrapper for
  legacy magic-0/1 frames, bare magic-2 batches, broker-stamped base offset
  in bytes 0..7). Any other payload (the AoQ passthrough face) stores BARE
  in ETS and journal — the kafka-legal serve frame is built at serve time
  (`Smalt.Messaging.Kafka.Log.fetch/3` serve-time framing law), never at
  store time.

  Replay law: kafka-shaped payloads restore their broker-stamped base
  offset (bytes 0..7); bare payloads carry no offset field, so replay
  assigns the journal-order offset (a per-pass cursor per `{topic, partition}`
  advancing by the parser's record count), which reproduces the original
  append-order offsets deterministically and makes replay idempotent over an
  intact table (frames already present by `{topic, partition, base}` are
  skipped).

  Index ownership: the ordered index (`<batches>_idx`) is created and owned by
  the log server only; readers never create tables and see an empty result if
  the index is absent.
  """

  use GenServer
  require Logger

  alias Smalt.Storage.JournalReader
  alias Smalt.Storage.JournalSink

  @kafka_event_type 0x4B46

  # -- lifecycle -----------------------------------------------------------------

  def start_link(opts) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  # -- stateless read helpers (over the named tables) ------------------------------

  @doc """
  Idempotently ensure the batches/next tables exist. The ordered index table
  is NEVER created here: it is owned by the log server (created in `init/1`),
  so a reader process can never become its owner and take it down on exit.
  """
  @spec ensure_tables({atom(), atom()} | keyword()) :: :ok
  def ensure_tables(tables) do
    {batches, next} = table_pair(tables)
    # Caller-created tables (any process other than the log server) carry
    # `heir: :init`, so a short-lived reader that wins the creation race can
    # never take the tables down with it when it exits.
    new_table(batches, :set, :init)
    new_table(next, :set, :init)
    :ok
  end

  # Race-tolerant creation: a concurrent creator makes :ets.new raise
  # ArgumentError (name taken), which is the success case here.
  defp new_table(name, type, heir) do
    if :ets.info(name) == :undefined do
      opts = [type, :named_table, :public, read_concurrency: true]

      opts =
        case heir && Process.whereis(heir) do
          pid when is_pid(pid) -> [{:heir, pid, []} | opts]
          _ -> opts
        end

      try do
        :ets.new(name, opts)
      rescue
        ArgumentError -> :ok
      end
    end

    :ok
  end

  # Ownership law: each shared table is owned by the log server, or by a
  # process that has named an heir (so it outlives its creator).
  # Non-fatal policy: a shared table owned by another live process without an
  # heir (e.g. created by a sibling server) is warned about, never a boot stop.
  @typedoc """
  Ownership class of a shared table relative to a log server pid:
  `:owned` (the server owns it), `:heir_protected` (owned by `:init` after its
  reader creator exited, or a live owner that named an heir), `:foreign_no_heir`
  (a live other process owns it and no heir is named: it dies with that
  process), `:absent`.
  """
  @type ownership :: :owned | :heir_protected | :foreign_no_heir | :absent

  @doc """
  Classify `table` against `server` (default: the calling process).
  """
  @spec ownership_status(atom(), pid() | nil) :: ownership()
  def ownership_status(table, server \\ self()) do
    case :ets.info(table, :owner) do
      :undefined ->
        :absent

      owner when owner == server ->
        :owned

      owner ->
        if owner == Process.whereis(:init) or :ets.info(table, :heir) != :none do
          :heir_protected
        else
          :foreign_no_heir
        end
    end
  end

  @doc """
  Introspect ownership of the batches/next/index tables of an instance:
  `%{table => ownership()}`. `server` is the log server's registered name or pid.
  """
  @spec table_ownership({atom(), atom()} | keyword(), GenServer.server()) :: %{
          atom() => ownership()
        }
  def table_ownership(
        tables \\ [batches: :smalt_kafka_batches, next: :smalt_kafka_next],
        server \\ __MODULE__
      ) do
    {batches, next} = table_pair(tables)

    pid =
      case server do
        p when is_pid(p) -> p
        name -> GenServer.whereis(name)
      end

    Map.new([batches, next, index_table(batches)], fn t -> {t, ownership_status(t, pid)} end)
  end

  # Non-fatal by design (Kafka.Log / Aoq.Storage legitimately share the named
  # tables): classify each table, log the foreign-no-heir case, and return the
  # classification map. Never a boot stop.
  defp verify_ownership(names) do
    Map.new(names, fn t ->
      status = ownership_status(t)

      if status == :foreign_no_heir do
        Logger.warning(
          "partition_log: table #{inspect(t)} owned by #{inspect(:ets.info(t, :owner))} without heir; continuing"
        )
      end

      {t, status}
    end)
  end

  defp trim_watermark(batches, topic, p) do
    case :ets.lookup(index_table(batches), {:trimmed, topic, p}) do
      [{_, w}] when is_integer(w) -> w
      _ -> 0
    end
  rescue
    ArgumentError -> 0
  end

  @doc "Name of the shared ordered index table derived from the batches table name."
  @spec index_table(atom()) :: atom()
  def index_table(batches), do: :"#{batches}_idx"

  # Upsert index rows + per-partition counters from the batches table, then
  # delete stale rows. Never empties the index, so concurrent readers always
  # see a populated (old or new) index. `{:trimmed, t, q}` watermark rows are
  # retention state, not derived from batches, and are preserved.
  defp rebuild_index(batches, idx) do
    keys = :ets.select(batches, [{{{:"$1", :"$2", :"$3"}, :_}, [], [{{:"$1", :"$2", :"$3"}}]}])
    desired = MapSet.new(keys)
    counts = Enum.frequencies_by(keys, fn {t, q, _} -> {t, q} end)

    Enum.each(keys, fn k -> :ets.insert(idx, {k}) end)
    Enum.each(counts, fn {{t, q}, n} -> :ets.insert(idx, {{:count, t, q}, n}) end)

    :ets.select(idx, [{{{:"$1", :"$2", :"$3"}}, [], [{{:"$1", :"$2", :"$3"}}]}])
    |> Enum.each(fn k ->
      unless MapSet.member?(desired, k), do: :ets.delete(idx, {elem(k, 0), elem(k, 1), elem(k, 2)})
    end)

    :ets.select(idx, [{{{:count, :"$1", :"$2"}, :_}, [], [{{:"$1", :"$2"}}]}])
    |> Enum.each(fn {t, q} ->
      unless Map.has_key?(counts, {t, q}), do: :ets.delete(idx, {:count, t, q})
    end)

    :ok
  end

  @doc "High watermark (next assignable offset) for {topic, partition} over `tables`."
  @spec high_watermark({atom(), atom()} | keyword(), String.t(), non_neg_integer()) ::
          non_neg_integer()
  def high_watermark(tables, topic, p) do
    {_batches, next} = table_pair(tables)

    try do
      case :ets.lookup(next, {topic, p}) do
        [{{_, _}, n}] when is_integer(n) -> n
        _ -> 0
      end
    rescue
      ArgumentError -> 0
    end
  end

  @doc """
  Batches for {topic, partition} whose last offset >= fetch_offset, ascending
  by base offset: `[%{base_offset, count, raw}]` — the generic projection.
  Face-level framing (the serve-time law) is each face wrapper's job.
  """
  @spec fetch({atom(), atom()} | keyword(), String.t(), non_neg_integer(), non_neg_integer()) :: [
          %{base_offset: non_neg_integer(), count: pos_integer(), raw: binary()}
        ]
  def fetch(tables, topic, p, fetch_offset) do
    {batches, _next} = table_pair(tables)
    idx = index_table(batches)

    try do
      start =
        case :ets.prev(idx, {topic, p, fetch_offset + 1}) do
          {^topic, ^p, _} = k -> k
          _ -> :ets.next(idx, {topic, p, -1})
        end

      collect(batches, idx, topic, p, fetch_offset, start, [])
    rescue
      # Index/batches absent (server not started or mid-restart): empty, never
      # a reader-created table.
      ArgumentError -> []
    end
  end

  defp collect(_b, _i, _t, _p, _off, :"$end_of_table", acc), do: Enum.reverse(acc)

  defp collect(b, i, t, p, off, {t, p, base} = k, acc) do
    acc =
      case :ets.lookup(b, k) do
        [{_, %{raw: raw, count: c}}] when base + c > off ->
          [%{base_offset: base, count: c, raw: raw} | acc]

        _ ->
          acc
      end

    collect(b, i, t, p, off, :ets.next(i, k), acc)
  end

  defp collect(_b, _i, _t, _p, _off, _other, acc), do: Enum.reverse(acc)

  @doc """
  Like `fetch/4` but typed on retention trim: when `fetch_offset` is below the
  earliest retained base of a partition that has been trimmed, returns
  `{:error, :offset_trimmed, earliest}`; otherwise `{:ok, batches}`.
  """
  @spec fetch_checked(
          {atom(), atom()} | keyword(),
          String.t(),
          non_neg_integer(),
          non_neg_integer()
        ) ::
          {:ok, [%{base_offset: non_neg_integer(), count: pos_integer(), raw: binary()}]}
          | {:error, :offset_trimmed, non_neg_integer()}
  def fetch_checked(tables, topic, p, fetch_offset) do
    {batches, _next} = table_pair(tables)

    # Trimmed-up-to watermark per partition, written only by drop_oldest.
    wm = trim_watermark(batches, topic, p)

    if fetch_offset < wm do
      {:error, :offset_trimmed, wm}
    else
      rows = fetch(tables, topic, p, fetch_offset)

      # Re-read after the fetch: a trim that landed in between may have
      # dropped rows at/after fetch_offset, so the result would silently skip.
      wm2 = trim_watermark(batches, topic, p)

      if fetch_offset < wm2 do
        {:error, :offset_trimmed, wm2}
      else
        {:ok, rows}
      end
    end
  end

  # -- write path (the named GenServer, single-writer law) --------------------------

  @doc """
  Append verified batches to partition `p` of `topic`, carrying `event_type`
  per call. Returns `{:ok, base_offset, count}` for the LAST batch, or the
  typed refusals (parser / sieve / journal-down; see the moduledoc).
  """
  @spec produce(GenServer.server(), String.t(), non_neg_integer(), [binary()], non_neg_integer()) ::
          {:ok, non_neg_integer(), pos_integer()} | {:error, term()}
  def produce(server, topic, p, raw_batches, event_type)
      when is_binary(topic) and is_integer(p) and p >= 0 do
    GenServer.call(server, {:produce, topic, p, raw_batches, event_type})
  end

  # -- GenServer -----------------------------------------------------------------

  @impl true
  def init(opts) do
    Process.set_label(Keyword.get(opts, :label, %{service: :kafka, role: :log}))

    dir =
      Keyword.get(opts, :dir) || Application.get_env(:smalt, :kafka_log_dir) ||
        "var/kafka-journal"

    tables = Keyword.get(opts, :tables) || [batches: :smalt_kafka_batches, next: :smalt_kafka_next]
    {batches_table, next_table} = {tables[:batches], tables[:next]}

    state = %{
      dir: dir,
      tables: {batches_table, next_table},
      sink: Keyword.get(opts, :sink, Smalt.Messaging.Kafka.Sink),
      parser: Keyword.get(opts, :parser, {Smalt.Messaging.Kafka.Records, :parse_verified, []}),
      fan_out: Keyword.get(opts, :fan_out, {Smalt.Messaging.Kafka.Log, :fan_out_eh, []}),
      guard: Keyword.get(opts, :guard, {Smalt.Messaging.Kafka.Log, :sieve, []}),
      event_type: Keyword.get(opts, :event_type, @kafka_event_type),
      log_prefix: Keyword.get(opts, :log_prefix, "kafka"),
      replayed: 0
    }

    # Server-created tables are owned by this process (no heir); tables a
    # reader already created carry an heir and survive their creator.
    new_table(batches_table, :set, nil)
    new_table(next_table, :set, nil)
    # The index is server-owned: created here, in the log process.
    new_table(index_table(batches_table), :ordered_set, nil)

    _classes = verify_ownership([batches_table, next_table, index_table(batches_table)])

    # Rows left in a heir-owned (reader-created) table by a previous server run
    # are folded into the fresh server-owned index by reconcile/1.
    replayed = do_replay_sealed(state)
    reconcile(state)

    if is_integer(replayed) and replayed > 0 do
      Logger.info("[#{state.log_prefix}] replayed #{replayed} batch(es) from sealed journal")
    end

    {:ok, %{state | replayed: replayed}}
  end

  @impl true
  def handle_call({:produce, topic, p, raw_batches, event_type}, _from, state) do
    reply =
      Enum.reduce(raw_batches, {:ok, 0, 0}, fn raw, acc ->
        case acc do
          {:ok, _, _} -> produce_one(state, topic, p, raw, event_type)
          e -> e
        end
      end)

    {:reply, reply, state}
  end

  @impl true
  def handle_call(:replay_sealed, _from, state) do
    n = do_replay_sealed(state)
    reconcile(state)
    {:reply, n, state}
  end

  # -- internals -----------------------------------------------------------------

  # VERBATIM from Kafka.Log produce_one, with the guard seam.
  defp produce_one(state, topic, p, raw, et) do
    case sieve(state.guard, raw) do
      {:admit, _} -> admit_one(state, topic, p, raw, et)
      {:andon, <<1::8, _len::16, reason::binary>>} -> {:error, {:policy_violation, reason}}
      {:andon, other} -> {:error, {:policy_violation, "guard-unresolved: " <> inspect(other)}}
    end
  end

  defp sieve(nil, _raw), do: {:admit, <<0::8>>}
  defp sieve({m, f, a}, raw), do: apply(m, f, [raw | a])

  # VERBATIM from Kafka.Log admit_one with the parser/store seams. The
  # `with` passthrough keeps parser refusals typed and direct
  # ({:error, :record_count_mismatch}, {:error, :too_short}, ...).
  defp admit_one(state, topic, p, raw, et) do
    with {:ok, count, records} <- parser(state.parser, raw) do
      base = high_watermark(state.tables, topic, p)
      {stored, count} = store_shape(raw, base, count)

      case JournalSink.append(state.sink, et, p, topic, stored) do
        {:ok, _seq} ->
          :ets.insert(batches_table(state), {{topic, p, base}, %{
            raw: stored,
            count: count,
            event_type: et
          }})

          :ets.insert(next_table(state), {{topic, p}, base + count})
          trim_retention(state, topic, p, base)
          fan_out(state.fan_out, topic, p, records)
          {:ok, base, count}

        {:error, reason} ->
          # JournalSink degraded mode still answers {:ok, seq}; a hard
          # {:error,_} here is a sink-down face — typed refusal, never a
          # fake ack. (prose verbatim)
          {:error, {:journal_down, reason}}
      end
    end
  end

  @default_max_batches 1_000_000

  @doc """
  Retention cap per partition: `Application.get_env(:smalt, :partition_log_max_batches)`,
  default #{@default_max_batches}. Non-positive-integer values fall back to the default.
  """
  @spec max_batches() :: pos_integer()
  def max_batches do
    case Application.get_env(:smalt, :partition_log_max_batches, @default_max_batches) do
      n when is_integer(n) and n > 0 -> n
      _ -> @default_max_batches
    end
  end

  # Retention: keep only the newest `max_batches()` batches of {topic, p}.
  # Only the batches table is trimmed; the next-offset row (high watermark)
  # is untouched, so offsets stay monotonic and hwm never regresses. Fetch
  # of a trimmed offset returns the surviving batches (base + count >
  # fetch_offset filter), never a crash. The O(1) table-size check keeps
  # the below-cap path free of scans.
  #
  # Per-partition accounting lives in a server-owned, public-read ordered_set
  # index (`<batches>_idx`): rows `{{topic, p, base}}` (oldest = smallest key,
  # O(log n)), one counter row `{{:count, topic, p}, n}`, and one retention
  # watermark row `{{:trimmed, topic, p}, up_to}` (offsets below `up_to` were
  # trimmed; set only by drop_oldest). The index is created in init/1 and
  # rebuilt by upsert+delete-stale in reconcile/1 (covers journal-replayed
  # batches), so readers never see it empty. Each produce is O(log n); only
  # the partition's own count gates the trim.
  defp trim_retention(state, topic, p, base) do
    batches = batches_table(state)
    idx = index_table(batches)
    ckey = {:count, topic, p}

    :ets.insert(idx, {{topic, p, base}})
    n = :ets.update_counter(idx, ckey, 1, {ckey, 0})

    drop_oldest(batches, idx, topic, p, n - max_batches())
    :ok
  end

  # Rebuild index + counters from the batches table (covers replayed batches),
  # then enforce the retention cap on every partition — durable across restart.
  defp reconcile(state) do
    batches = batches_table(state)
    idx = index_table(batches)
    rebuild_index(batches, idx)

    :ets.select(idx, [{{{:count, :"$1", :"$2"}, :"$3"}, [], [{{:"$1", :"$2", :"$3"}}]}])
    |> Enum.each(fn {t, q, n} -> drop_oldest(batches, idx, t, q, n - max_batches()) end)

    :ok
  end

  defp drop_oldest(_batches, _idx, _topic, _p, excess) when excess <= 0, do: :ok

  defp drop_oldest(batches, idx, topic, p, excess) do
    case :ets.next(idx, {topic, p, -1}) do
      {^topic, ^p, b} = k when is_integer(b) ->
        c =
          case :ets.lookup(batches, k) do
            [{_, %{count: c}}] when is_integer(c) -> c
            _ -> 1
          end

        # Watermark first: a reader seeing the batch gone must see the trim.
        wkey = {:trimmed, topic, p}
        prev = case :ets.lookup(idx, wkey) do
          [{_, w}] -> w
          _ -> 0
        end

        :ets.insert(idx, {wkey, max(prev, b + c)})
        :ets.delete(idx, k)
        :ets.delete(batches, k)
        :ets.update_counter(idx, {:count, topic, p}, -1)
        drop_oldest(batches, idx, topic, p, excess - 1)

      _ ->
        :ok
    end
  end

  # Store-shape law: kafka-batch-shaped inputs keep the AZ-1 store framing
  # verbatim (store_raw wrapper for legacy frames + broker-stamped base
  # offset); any other payload (AoQ passthrough face) stores BARE.
  defp store_shape(raw, base, count) do
    if kafka_batch_shape?(raw) do
      {raw |> store_raw(base) |> stamp_base_offset(base), count}
    else
      {raw, count}
    end
  end

  defp parser({m, f, a}, raw), do: apply(m, f, [raw | a])

  defp fan_out(nil, _topic, _p, _records), do: :ok
  defp fan_out({m, f, a}, topic, p, records), do: apply(m, f, [topic, p, records | a])

  # Kafka-batch shape dispatch (bytes-only, face-agnostic): a magic-2 batch
  # header, or a legacy magic-0/1 record frame.
  defp kafka_batch_shape?(<<_::binary-size(16), 2::integer-size(8), _::binary>>), do: true

  defp kafka_batch_shape?(<<_crc::unsigned-integer-size(32), m::integer-size(8), _::8, _::binary>>)
       when m in [0, 1],
       do: true

  defp kafka_batch_shape?(_), do: false

  # Patch the broker-assigned base offset into bytes 0..7. Uniform across
  # magics: a magic-2 batch's first 8 bytes are the baseOffset field; a
  # legacy magic-0/1 stored frame keeps its {offset, size} wrapper, whose
  # first 8 bytes are the offset field. The patch is CRC-neutral in both
  # layouts (neither CRC covers the wrapper/offset prefix), and the CRC
  # still verifies client-side on fetch-back. (prose verbatim)
  defp stamp_base_offset(raw, base) do
    <<_::binary-size(8), rest::binary>> = raw
    <<base::signed-integer-size(64), rest::binary>>
  end

  # Legacy magic-0/1 stored frames keep the {offset, size} wrapper so the
  # broker-assigned offset survives journal replay law byte-exact (the
  # stripped frame carries no offset field). Magic-2 batches carry the
  # offset field in the batch header itself and are stored bare. (verbatim)
  defp store_raw(<<_::binary-size(16), 2::integer-size(8), _::binary>> = raw, _base), do: raw

  defp store_raw(raw, base) do
    <<base::signed-integer-size(64), byte_size(raw)::unsigned-integer-size(32), raw::binary>>
  end

  # Record count out of a STORED raw (magic-2 batch or legacy wrapped
  # frame). (verbatim; the count dispatch rides the engine's own shape
  # check plus the Records counter)
  defp stored_count(<<_::binary-size(12), rest::binary>>) do
    case rest do
      <<_::binary-size(4), m::integer-size(8), _::binary>> when m in [0, 1, 2] ->
        Smalt.Messaging.Kafka.Records.count(rest)

      _ ->
        {:ok, 1}
    end
  end

  defp stored_count(_), do: {:ok, 1}

  # Always returns a replayed-frame count (integer). Discovery refusals are
  # logged typed and count as 0 — never an {:error, _} leaking into callers.
  # Bare-payload offsets are assigned from a per-pass ordinal cursor (journal
  # order), not the live hwm, so replaying onto an intact table is idempotent.
  defp do_replay_sealed(%{dir: dir, log_prefix: prefix} = state) do
    case JournalReader.discover_sealed_segments(dir) do
      {:ok, segs} ->
        {n, _cursor} = replay_segments(state, segs)
        n

      other ->
        Logger.error("[#{prefix}] sealed segment discovery refused: #{inspect(other)}")
        0
    end
  end

  defp replay_segments(%{log_prefix: prefix} = state, segs) do
    Enum.reduce(segs, {0, %{}}, fn seg, acc ->
      case JournalReader.read_sealed_segment(seg) do
        {:ok, frames} ->
          Enum.reduce(frames, acc, fn f, {n, cur} = a ->
            if f.event_type == state.event_type do
              restore_frame(state, f, n, cur)
            else
              a
            end
          end)

        {:error, reason} ->
          # Sealed-reader integrity refusal is fail-closed upstream: a
          # refusal here logs typed and skips the segment — replay is
          # best-effort at boot because the reader already quarantined
          # completeness failures; integrity failures remain loud.
          Logger.error(
            "[#{prefix}] sealed segment replay refused (#{Path.basename(seg)}): #{inspect(reason)}"
          )

          acc
      end
    end)
  end

  defp restore_frame(state, f, n, cursor) do
    {batches, next} = state.tables
    {base, count, cursor} = frame_base(state, f, cursor)
    key = {f.key, f.table_id, base}

    # Frames below the retention watermark were dropped on purpose: never
    # resurrect them (the cursor above still advanced, keeping offsets exact).
    # Only actually-inserted frames count toward the replay total.
    cond do
      base < trim_watermark(batches, f.key, f.table_id) ->
        {n, cursor}

      :ets.member(batches, key) ->
        {n, cursor}

      true ->
        :ets.insert(batches, {key, %{raw: f.payload, count: count, event_type: f.event_type}})

        {t, q, base} = key
        cur = high_watermark(state.tables, t, q)
        if base + count > cur, do: :ets.insert(next, {{t, q}, base + count})
        {n + 1, cursor}
    end
  end

  # Base offset + record count of a stored frame (replay law, moduledoc).
  # Kafka-shaped payloads carry the broker-stamped base in bytes 0..7. Bare
  # payloads (AoQ face) carry none: replay assigns the journal-order offset
  # from a per-pass cursor per {topic, partition} (the original append-order
  # offsets), advancing by the parser-reported record count.
  defp frame_base(state, f, cursor) do
    if kafka_batch_shape?(f.payload) do
      count =
        case stored_count(f.payload) do
          {:ok, c} -> c
          _ -> 1
        end

      base =
        case f.payload do
          <<base::signed-integer-size(64), _::binary>> -> base
          _ -> 0
        end

      {base, count, cursor}
    else
      count =
        case parser(state.parser, f.payload) do
          {:ok, c, _} when is_integer(c) and c > 0 -> c
          _ -> 1
        end

      ck = {f.key, f.table_id}
      base = Map.get(cursor, ck, 0)
      {base, count, Map.put(cursor, ck, base + count)}
    end
  end

  defp batches_table(state), do: elem(state.tables, 0)
  defp next_table(state), do: elem(state.tables, 1)

  defp table_pair(tables) when is_tuple(tables), do: tables
  defp table_pair(tables) when is_list(tables), do: {tables[:batches], tables[:next]}
end
