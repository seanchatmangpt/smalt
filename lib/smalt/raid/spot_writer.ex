defmodule Smalt.Raid.SpotWriter do
  @moduledoc """
  Idempotent MDS stripe writer that survives spot/preemptible cloud instances.

  Each cloud has an IMDS-style endpoint; a `GET /latest/meta-data/spot/instance-action`
  answering 200 is a preempt notice (404 means none). The writer polls those endpoints
  from a Task (the GenServer never blocks on the probe) and schedules the next poll via
  `Process.send_after/3` once the previous result is applied. While a cloud is marked
  down the writer stops attempting it and keeps writing stripes to the surviving
  clouds (needs `:quorum` acks, default 2 with `k = 2`). When the notice clears, the
  stripes written degraded are scrubbed back to full 4-shard redundancy.

  Transactions are keyed by `txid`:

    * same `txid`, same payload checksum, committed stripe verifiable (meta present and
      at least `k` shards pass their SHA-256 check) -> `{:ok, :duplicate}`, no write;
    * same `txid`, different payload checksum -> `{:error, :txid_conflict}`;
    * `txid` known but torn (meta missing, or fewer than `k` verifiable shards) -> the
      write is redone, never reported as a duplicate.

  "Meta present" is whatever the backend's `get_meta/2` answers; backends that need a
  metadata quorum across clouds (the wire backend) enforce that inside `get_meta/2`.

  Healing runs in a bounded Task (batches of #{8} txids, `:heal_timeout_ms` per batch).
  A stripe is abandoned with the typed `{:heal_abandoned, reason, attempts}` (Logger error +
  `[:smalt, :raid, :spot_writer, :heal_abandoned]` telemetry) after `:max_heal_attempts`
  transient failures, or immediately on a permanent error (`:not_found`,
  `:insufficient_shards`, ...). See `abandoned/2`.

  Options: `:backend` (a `Smalt.Raid.L14StripeBackend`, default
  `Smalt.Raid.WireHttpBackend`), `:backend_opts` (passed to the backend's `init/1`), `:imds`
  (`%{cloud => base_url}`), `:poll_ms` (default 20), `:k` (default 2), `:quorum`
  (default 2), `:max_heal_attempts` (default 20), `:heal_timeout_ms` (default 10_000),
  `:max_retained` (default 100_000; cap on the in-memory committed set), `:max_abandoned`
  (default 1_000_000; cap on the in-memory abandoned set) and `:max_pending` (default
  100_000; cap on stripes awaiting heal).

  Retention policy: both retained sets evict oldest-inserted first, each eviction emitting
  `[:smalt, :raid, :spot_writer, :evicted]` with measurements `%{count: 1}` and metadata
  `%{set: :committed | :abandoned, txid: id}`. `status/2` reports `evicted` (total) split
  into `evicted_committed` and `evicted_abandoned`. The abandoned set is the only in-memory
  under-replication signal, so it has its own cap, deliberately larger than the committed
  cap: committed ids are cheap to forget (durable state decides idempotency), abandoned ids
  are not. An evicted abandoned id that is written again is redone and leaves the set.
  Idempotency never depends on the in-memory sets, so evicted ids still dedupe.

  Heal backpressure: the pending set never grows past `:max_pending`. A new under-replicated
  stripe arriving at the cap is refused (not tracked for heal) with telemetry
  `[:smalt, :raid, :spot_writer, :heal_dropped]` (measurements `%{count: 1}`, metadata
  `%{txid: id, pending: size}`); a duplicate submit of that txid re-marks it once room exists.

  Client calls take an explicit timeout: `write/4` and `read/3` default to
  #{30_000} ms (large stripes over the wire), `status/2`, `committed/2` and `abandoned/2`
  to #{5_000} ms.
  """

  use GenServer

  require Logger

  alias Smalt.Raid.{MdsCodec, MdsStore, WireHttp, WireHttpBackend}

  @clouds [:aws, :azure, :gcp, :oci]
  @imds_path "/latest/meta-data/spot/instance-action"

  @default_io_timeout 30_000
  @default_query_timeout 5_000
  @heal_batch 8
  @default_max_heal_attempts 20
  @default_heal_timeout_ms 10_000
  @permanent_heal_errors [
    :not_found,
    :insufficient_shards,
    :not_mds_stripe,
    :checksum_mismatch,
    :invalid_stripe,
    :incomplete_shard_hashes
  ]

  defmodule Retention do
    @moduledoc false
    # Insertion-ordered bounded map. Each key carries the sequence number of its first
    # insertion; the queue holds `{seq, key}` and entries whose seq no longer matches the
    # map (deleted or re-inserted keys) are stale and skipped on eviction.

    @type t :: %{
            cap: pos_integer(),
            seq: non_neg_integer(),
            map: %{term() => {non_neg_integer(), term()}},
            queue: :queue.queue({non_neg_integer(), term()}),
            qlen: non_neg_integer()
          }

    @spec new(pos_integer()) :: t()
    def new(cap), do: %{cap: cap, seq: 0, map: %{}, queue: :queue.new(), qlen: 0}

    @spec size(t()) :: non_neg_integer()
    def size(%{map: m}), do: map_size(m)

    @spec member?(t(), term()) :: boolean()
    def member?(%{map: m}, key), do: is_map_key(m, key)

    @spec keys(t()) :: [term()]
    def keys(%{map: m}), do: Map.keys(m)

    @spec to_map(t()) :: map()
    def to_map(%{map: m}), do: Map.new(m, fn {k, {_seq, v}} -> {k, v} end)

    @doc "Inserts or updates `key`; returns the keys evicted (oldest first) to honour the cap."
    @spec put(t(), term(), term()) :: {t(), [term()]}
    def put(%{map: m} = r, key, val) do
      case m do
        %{^key => {seq, _}} ->
          {%{r | map: Map.put(m, key, {seq, val})}, []}

        _ ->
          seq = r.seq + 1

          r = %{
            r
            | seq: seq,
              map: Map.put(m, key, {seq, val}),
              queue: :queue.in({seq, key}, r.queue),
              qlen: r.qlen + 1
          }

          evict(r, [])
      end
    end

    @spec delete(t(), term()) :: t()
    def delete(%{map: m} = r, key) do
      if is_map_key(m, key), do: compact(%{r | map: Map.delete(m, key)}), else: r
    end

    defp evict(%{map: m, cap: cap} = r, acc) when map_size(m) <= cap, do: {r, Enum.reverse(acc)}

    defp evict(r, acc) do
      {{:value, {seq, key}}, q} = :queue.out(r.queue)
      r = %{r | queue: q, qlen: r.qlen - 1}

      case r.map do
        %{^key => {^seq, _}} -> evict(%{r | map: Map.delete(r.map, key)}, [key | acc])
        _ -> evict(r, acc)
      end
    end

    # Deletes leave stale queue entries; rebuild once they outnumber live ones 2:1 so the
    # queue stays O(cap).
    defp compact(%{qlen: qlen, cap: cap, map: m} = r) when qlen > 2 * cap + 16 do
      live = m |> Enum.map(fn {k, {s, _}} -> {s, k} end) |> Enum.sort()
      %{r | queue: :queue.from_list(live), qlen: length(live)}
    end

    defp compact(r), do: r
  end

  @default_max_retained 100_000
  @default_max_abandoned 1_000_000
  @default_max_pending 100_000

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, Keyword.take(opts, [:name]))

  @doc "Writes `payload` under `txid` idempotently (default timeout 30_000 ms)."
  @spec write(GenServer.server(), String.t(), binary(), timeout()) ::
          {:ok, :written | :duplicate} | {:error, term()}
  def write(server, txid, payload, timeout \\ @default_io_timeout),
    do: GenServer.call(server, {:write, txid, payload}, timeout)

  @doc "Reads the payload for `txid` (default timeout 30_000 ms)."
  @spec read(GenServer.server(), String.t(), timeout()) :: {:ok, binary()} | {:error, term()}
  def read(server, txid, timeout \\ @default_io_timeout),
    do: GenServer.call(server, {:read, txid}, timeout)

  @doc "Observable state: clouds down, committed count, stripes awaiting heal, abandoned count."
  @spec status(GenServer.server(), timeout()) :: %{
          down: [atom()],
          committed: non_neg_integer(),
          pending: non_neg_integer(),
          abandoned: non_neg_integer(),
          evicted: non_neg_integer(),
          evicted_committed: non_neg_integer(),
          evicted_abandoned: non_neg_integer()
        }
  def status(server, timeout \\ @default_query_timeout), do: GenServer.call(server, :status, timeout)

  @doc "All committed transaction ids (default timeout 5_000 ms)."
  @spec committed(GenServer.server(), timeout()) :: [String.t()]
  def committed(server, timeout \\ @default_query_timeout), do: GenServer.call(server, :committed, timeout)

  @doc "Stripes whose heal was abandoned: `%{txid => {:heal_abandoned, reason, attempts}}`."
  @spec abandoned(GenServer.server(), timeout()) :: %{String.t() => {:heal_abandoned, term(), non_neg_integer()}}
  def abandoned(server, timeout \\ @default_query_timeout), do: GenServer.call(server, :abandoned, timeout)

  @impl true
  def init(opts) do
    k = Keyword.get(opts, :k, 2)
    quorum = Keyword.get(opts, :quorum, 2)

    be = Keyword.get(opts, :backend, WireHttpBackend)

    max_retained = Keyword.get(opts, :max_retained, @default_max_retained)
    max_abandoned = Keyword.get(opts, :max_abandoned, @default_max_abandoned)
    max_pending = Keyword.get(opts, :max_pending, @default_max_pending)

    with {:k, true} <- {:k, k in [2, 3]},
         {:max_retained, true} <- {:max_retained, is_integer(max_retained) and max_retained > 0},
         {:max_abandoned, true} <- {:max_abandoned, is_integer(max_abandoned) and max_abandoned > 0},
         {:max_pending, true} <- {:max_pending, is_integer(max_pending) and max_pending > 0},
         {:quorum, true} <- {:quorum, is_integer(quorum) and quorum >= k and quorum <= length(@clouds)},
         {:ok, bs} <- be.init(Keyword.get(opts, :backend_opts, [])) do
      {:ok,
       %{
         be: be,
         bs: bs,
         imds: Keyword.get(opts, :imds, %{}),
         poll_ms: Keyword.get(opts, :poll_ms, 20),
         k: k,
         quorum: quorum,
         max_heal_attempts: Keyword.get(opts, :max_heal_attempts, @default_max_heal_attempts),
         heal_timeout_ms: Keyword.get(opts, :heal_timeout_ms, @default_heal_timeout_ms),
         down: MapSet.new(),
         # txid => %{attempts: non_neg_integer, timer: reference | nil, tag: reference | nil}
         pending: %{},
         committed: Retention.new(max_retained),
         # txid => {:heal_abandoned, reason, attempts}
         abandoned: Retention.new(max_abandoned),
         max_pending: max_pending,
         evicted: 0,
         evicted_committed: 0,
         evicted_abandoned: 0,
         # in-flight IMDS probe Task (nil when idle)
         polling: nil,
         # in-flight heal batch: %{task, snap, txids, timer} (nil when idle)
         healing: nil,
         # FIFO of txids awaiting a heal batch, with a MapSet mirror for O(1) membership
         heal_queue: :queue.new(),
         heal_set: MapSet.new()
       }, {:continue, :poll}}
    else
      {:k, false} -> {:stop, :invalid_k}
      {:max_retained, false} -> {:stop, :invalid_max_retained}
      {:max_abandoned, false} -> {:stop, :invalid_max_abandoned}
      {:max_pending, false} -> {:stop, :invalid_max_pending}
      {:quorum, false} -> {:stop, {:invalid_quorum, MdsStore.partition_code()}}
      {:error, reason} -> {:stop, {:backend_init_failed, reason}}
    end
  end

  @impl true
  def handle_continue(:poll, st), do: {:noreply, start_probe(st)}

  @impl true
  def handle_info(:poll_imds, %{polling: nil} = st), do: {:noreply, start_probe(st)}
  def handle_info(:poll_imds, st), do: {:noreply, st}

  # IMDS probe result (the next poll is scheduled only after the result is applied).
  def handle_info({ref, {:probe, down}}, %{polling: %{ref: ref}} = st) do
    Process.demonitor(ref, [:flush])
    {:noreply, apply_poll(%{st | polling: nil}, down)}
  end

  # Heal batch result.
  def handle_info({ref, {:heal_batch, results, bs}}, %{healing: %{task: %{ref: ref}}} = st) do
    Process.demonitor(ref, [:flush])
    {:noreply, finish_heal(st, results, bs)}
  end

  def handle_info({:heal_timeout, ref}, %{healing: %{task: %{ref: ref} = task, txids: txids, snap: snap}} = st) do
    case Task.shutdown(task, :brutal_kill) do
      {:ok, {:heal_batch, results, bs}} -> {:noreply, finish_heal(st, results, bs)}
      _ -> {:noreply, finish_heal(st, Enum.map(txids, &{&1, {:error, :heal_timeout}}), snap)}
    end
  end

  def handle_info({:heal, txid, tag}, st) do
    case st.pending do
      %{^txid => %{tag: ^tag} = entry} ->
        st = put_in(st.pending[txid], %{entry | timer: nil, tag: nil})
        {:noreply, if(MapSet.size(st.down) == 0, do: enqueue_heal(st, [txid]), else: st)}

      # Stale heal (superseded by a reschedule, a recovery heal, or completed).
      _ ->
        {:noreply, st}
    end
  end

  def handle_info(_other, st), do: {:noreply, st}

  @impl true
  def handle_call({:write, txid, payload}, _from, st) do
    case classify(st, txid, :crypto.hash(:sha256, payload)) do
      :duplicate ->
        st = retain(st, :committed, txid, true)
        {:reply, {:ok, :duplicate}, remark_if_under_replicated(st, txid)}

      :conflict ->
        {:reply, {:error, :txid_conflict}, st}

      {:write, existed?} ->
        do_write(st, txid, payload, existed?)
    end
  end

  def handle_call({:read, txid}, _from, st),
    do: {:reply, MdsStore.get(st.be, st.bs, txid), st}

  def handle_call(:status, _from, st) do
    {:reply,
     %{
       down: MapSet.to_list(st.down) |> Enum.sort(),
       committed: Retention.size(st.committed),
       pending: map_size(st.pending),
       abandoned: Retention.size(st.abandoned),
       evicted: st.evicted,
       evicted_committed: st.evicted_committed,
       evicted_abandoned: st.evicted_abandoned
     }, st}
  end

  def handle_call(:committed, _from, st), do: {:reply, Retention.keys(st.committed), st}
  def handle_call(:abandoned, _from, st), do: {:reply, Retention.to_map(st.abandoned), st}

  # Bounded retention: inserting past `:max_retained` evicts the oldest-inserted ids from the
  # in-memory observability sets (typed telemetry `[:smalt, :raid, :spot_writer, :evicted]`).
  # Idempotency is decided from durable backend state in `classify/3`, so an evicted id
  # still dedupes (or conflicts) correctly; only the in-memory listing forgets it.
  defp retain(st, set, txid, val) do
    {r, evicted} = Retention.put(Map.fetch!(st, set), txid, val)

    Enum.each(evicted, fn id ->
      :telemetry.execute(
        [:smalt, :raid, :spot_writer, :evicted],
        %{count: 1},
        %{set: set, txid: id}
      )
    end)

    n = length(evicted)
    st = %{st | set => r, evicted: st.evicted + n}

    case set do
      :committed -> %{st | evicted_committed: st.evicted_committed + n}
      :abandoned -> %{st | evicted_abandoned: st.evicted_abandoned + n}
    end
  end

  # --- write path ---

  defp do_write(st, txid, payload, existed?) do
    opts = [k: st.k, quorum: st.quorum, skip: MapSet.to_list(st.down), check_existing: existed?]

    case MdsStore.put_acked(st.be, st.bs, txid, payload, opts) do
      {:ok, bs, _stripe, acked} ->
        st = %{st | bs: bs, abandoned: Retention.delete(st.abandoned, txid)}
        st = retain(st, :committed, txid, true)
        st = if length(acked) < length(@clouds), do: mark_pending(st, txid), else: st
        {:reply, {:ok, :written}, st}

      # Refused write whose partial-shard rollback also failed: the reason is surfaced
      # to the caller unchanged and logged; the txid is NOT committed.
      {:error, {:partition_refused, code, {:rollback_failed, reason}}} = err ->
        Logger.error(
          "spot_writer: write #{txid} refused (0x#{Integer.to_string(code, 16)}) and rollback failed: #{inspect(reason)}"
        )

        {:reply, err, st}

      {:error, _} = err ->
        {:reply, err, st}
    end
  end

  # Decides between duplicate / conflict / (re)write from durable state, never from the
  # in-memory committed set alone: a torn commit is not a duplicate.
  defp classify(st, txid, checksum) do
    case st.be.get_meta(st.bs, txid) do
      {:ok, %{checksum: c}} when is_binary(c) and c != checksum ->
        :conflict

      {:ok, %{checksum: ^checksum}} ->
        if verifiable?(st, txid), do: :duplicate, else: {:write, true}

      {:ok, _foreign} ->
        :conflict

      _ ->
        {:write, false}
    end
  end

  defp verifiable?(st, txid) do
    case MdsStore.load(st.be, st.bs, txid) do
      {:ok, %{k: k} = stripe} -> map_size(MdsCodec.valid_shards(stripe)) >= k
      _ -> false
    end
  end

  # --- polling (probe runs in a Task; the GenServer never blocks on IMDS) ---

  defp start_probe(st) do
    urls = for cloud <- @clouds, url = Map.get(st.imds, cloud), is_binary(url), do: {cloud, url}

    case urls do
      [] ->
        apply_poll(st, MapSet.new())

      _ ->
        task = Task.async(fn -> {:probe, probe(urls)} end)
        %{st | polling: task}
    end
  end

  defp probe(urls) do
    for {cloud, url} <- urls, preempted?(url), into: MapSet.new(), do: cloud
  end

  defp apply_poll(st, down) do
    recovered? = MapSet.size(MapSet.difference(st.down, down)) > 0
    # :down (not :skip) keeps meta quorum while giving down clouds the short timeout.
    bs = if is_map(st.bs) and Map.has_key?(st.bs, :down), do: %{st.bs | down: MapSet.to_list(down)}, else: st.bs
    st = %{st | down: down, bs: bs}

    st =
      cond do
        recovered? -> heal_all_now(st)
        MapSet.size(down) == 0 -> schedule_unscheduled(st)
        true -> st
      end

    Process.send_after(self(), :poll_imds, st.poll_ms)
    st
  end

  defp preempted?(url) do
    match?({:ok, %{status: 200}}, WireHttp.request("GET", url <> @imds_path, [], <<>>, timeout: 500))
  rescue
    e ->
      Logger.warning(
        "Smalt.Raid.SpotWriter.preempted?/1 unexpected error probing #{url}: #{inspect(e.__struct__)}"
      )

      reraise e, __STACKTRACE__
  catch
    # An exit from a dead HTTP client pool reads as "no notice"; unexpected exits
    # propagate instead of silently reporting no preemption notice.
    :exit, reason when reason in [:noproc, :normal, :shutdown] ->
      false

    :exit, {:noproc, _} ->
      false

    :exit, reason ->
      Logger.warning(
        "Smalt.Raid.SpotWriter.preempted?/1 unexpected exit probing #{url}: #{inspect(Smalt.SafeLog.reason_class(reason))}"
      )

      exit(reason)
  end

  @max_backoff_ms 1_000

  defp mark_pending(st, txid) do
    if not is_map_key(st.pending, txid) and map_size(st.pending) >= st.max_pending do
      :telemetry.execute(
        [:smalt, :raid, :spot_writer, :heal_dropped],
        %{count: 1},
        %{txid: txid, pending: map_size(st.pending)}
      )

      st
    else
      st = %{st | pending: Map.put(st.pending, txid, %{attempts: 0, timer: nil, tag: nil})}
      if MapSet.size(st.down) == 0, do: schedule(st, txid), else: st
    end
  end

  # A duplicate submit re-marks a stripe that is missing shards as pending heal.
  defp remark_if_under_replicated(st, txid) do
    if Map.has_key?(st.pending, txid) do
      st
    else
      missing? = MdsStore.digest(st.be, st.bs, txid) |> Map.values() |> Enum.member?(:missing)
      if missing?, do: mark_pending(st, txid), else: st
    end
  end

  # Per-txid retry via send_after with exponential backoff (scheduling, not coordination).
  # Each schedule mints a fresh tag; a heal carrying any other tag is stale and ignored.
  defp schedule(st, txid) do
    %{attempts: n, timer: old} = Map.fetch!(st.pending, txid)
    if old, do: Process.cancel_timer(old)
    delay = min(st.poll_ms * Integer.pow(2, min(n, 16)), @max_backoff_ms)
    tag = make_ref()
    ref = Process.send_after(self(), {:heal, txid, tag}, delay)
    put_in(st.pending[txid], %{attempts: n, timer: ref, tag: tag})
  end

  defp schedule_unscheduled(st) do
    Enum.reduce(st.pending, st, fn
      {txid, %{timer: nil}}, acc -> schedule(acc, txid)
      _, acc -> acc
    end)
  end

  # --- healing (bounded batches in a Task; results come back as messages) ---

  # A cloud recovered: queue every pending stripe now and reset backoff.
  defp heal_all_now(st) do
    st =
      Enum.reduce(Map.keys(st.pending), st, fn txid, acc ->
        %{timer: t} = Map.fetch!(acc.pending, txid)
        if t, do: Process.cancel_timer(t)
        put_in(acc.pending[txid], %{attempts: 0, timer: nil, tag: nil})
      end)

    enqueue_heal(st, Map.keys(st.pending))
  end

  defp enqueue_heal(st, txids) do
    {queue, set} =
      Enum.reduce(txids, {st.heal_queue, st.heal_set}, fn txid, {q, s} ->
        if MapSet.member?(s, txid), do: {q, s}, else: {:queue.in(txid, q), MapSet.put(s, txid)}
      end)

    maybe_start_heal(%{st | heal_queue: queue, heal_set: set})
  end

  defp maybe_start_heal(%{healing: nil} = st) do
    if MapSet.size(st.heal_set) == 0 do
      st
    else
      {batch, queue, set} = take_batch(st.heal_queue, st.heal_set, @heal_batch, [])
      {be, snap} = {st.be, st.bs}
      task = Task.async(fn -> run_heal(be, snap, batch) end)
      timer = Process.send_after(self(), {:heal_timeout, task.ref}, st.heal_timeout_ms)
      %{st | heal_queue: queue, heal_set: set, healing: %{task: task, snap: snap, txids: batch, timer: timer}}
    end
  end

  defp maybe_start_heal(st), do: st

  defp take_batch(queue, set, 0, acc), do: {Enum.reverse(acc), queue, set}

  defp take_batch(queue, set, n, acc) do
    case :queue.out(queue) do
      {{:value, txid}, rest} -> take_batch(rest, MapSet.delete(set, txid), n - 1, [txid | acc])
      {:empty, queue} -> {Enum.reverse(acc), queue, set}
    end
  end

  defp run_heal(be, bs, txids) do
    {results, bs} =
      Enum.map_reduce(txids, bs, fn txid, bs ->
        case safe_scrub(be, bs, txid) do
          {:ok, bs2, _healed} -> {{txid, :ok}, bs2}
          {:error, reason} -> {{txid, {:error, reason}}, bs}
        end
      end)

    {:heal_batch, results, bs}
  end

  defp safe_scrub(be, bs, txid) do
    MdsStore.scrub(be, bs, txid)
  rescue
    e -> {:error, {:heal_crashed, Exception.message(e)}}
  catch
    kind, reason -> {:error, {:heal_crashed, {kind, reason}}}
  end

  defp finish_heal(%{healing: %{timer: timer, snap: snap}} = st, results, bs) do
    Process.cancel_timer(timer)
    # The Task worked from a snapshot of the functionally-threaded backend state; if a
    # write advanced the state meanwhile, the Task's state is discarded and its txids retried.
    same? = st.bs == snap
    st = %{st | healing: nil, bs: if(same?, do: bs, else: st.bs)}

    st =
      Enum.reduce(results, st, fn
        {txid, _}, acc when not is_map_key(acc.pending, txid) -> acc
        {txid, :ok}, acc when same? -> cancel_and_delete(acc, txid)
        {txid, :ok}, acc -> retry(acc, txid, false, :state_advanced)
        {txid, {:error, reason}}, acc -> failed_heal(acc, txid, reason)
      end)

    maybe_start_heal(st)
  end

  defp cancel_and_delete(st, txid) do
    case st.pending do
      %{^txid => %{timer: t}} when not is_nil(t) -> Process.cancel_timer(t)
      _ -> :ok
    end

    %{st | pending: Map.delete(st.pending, txid)}
  end

  defp failed_heal(st, txid, reason) do
    if permanent?(reason), do: abandon(st, txid, reason), else: retry(st, txid, true, reason)
  end

  defp permanent?(reason) when reason in @permanent_heal_errors, do: true
  defp permanent?(_), do: false

  defp retry(st, txid, count?, _reason) when not count?, do: schedule(st, txid)

  defp retry(st, txid, _count?, reason) do
    entry = Map.fetch!(st.pending, txid)
    attempts = entry.attempts + 1

    if attempts >= st.max_heal_attempts do
      abandon(st, txid, {:max_attempts, reason}, attempts)
    else
      st = put_in(st.pending[txid], %{entry | attempts: attempts})
      schedule(st, txid)
    end
  end

  defp abandon(st, txid, reason), do: abandon(st, txid, reason, Map.fetch!(st.pending, txid).attempts + 1)

  defp abandon(st, txid, reason, attempts) do
    Logger.error("spot_writer: heal_abandoned txid=#{txid} attempts=#{attempts} reason=#{inspect(reason)}")

    :telemetry.execute(
      [:smalt, :raid, :spot_writer, :heal_abandoned],
      %{attempts: attempts},
      %{txid: txid, reason: reason}
    )

    st = cancel_and_delete(st, txid)
    retain(st, :abandoned, txid, {:heal_abandoned, reason, attempts})
  end
end

defmodule Smalt.Raid.ImdsSpotSim do
  @moduledoc """
  Deterministic, pure simulator of the AWS IMDSv2 spot-interruption surface.

  State is a plain map threaded through `handle/5`; the clock is always an argument
  (`now_ms`), never read from the wall clock, and nothing sleeps. A thin transport (a Plug
  or test harness) maps a request onto `handle/5` and writes back the returned response.

  Surface:

    * `PUT /latest/api/token` requires header `X-aws-ec2-metadata-token-ttl-seconds`
      (integer 1..21600) and answers 200 with a token body; missing/invalid TTL is 400.
    * `GET /latest/meta-data/spot/instance-action` requires a live token in header
      `X-aws-ec2-metadata-token` (else 401), then answers 404 until `trigger_interruption/3`
      is called, and 200 with `{"action":"terminate","time":"<iso8601>"}` afterwards.

  Header names are matched case-insensitively. Unknown paths answer 404, wrong methods 405.
  No input raises; every refusal is a typed response map.

  ## Examples

      iex> alias Smalt.Raid.ImdsSpotSim, as: Sim
      iex> s = Sim.new()
      iex> {%{status: 400}, s} = Sim.handle(s, "PUT", "/latest/api/token", [], 0)
      iex> {%{status: 401}, s} = Sim.handle(s, "GET", "/latest/meta-data/spot/instance-action", [], 0)
      iex> {%{status: 200, body: tok}, s} =
      ...>   Sim.handle(s, "PUT", "/latest/api/token", [{"x-aws-ec2-metadata-token-ttl-seconds", "60"}], 0)
      iex> h = [{"X-aws-ec2-metadata-token", tok}]
      iex> {%{status: 404}, s} = Sim.handle(s, "GET", "/latest/meta-data/spot/instance-action", h, 1)
      iex> s = Sim.trigger_interruption(s, 1_700_000_000_000, 120_000)
      iex> {%{status: 200, body: body}, _s} =
      ...>   Sim.handle(s, "GET", "/latest/meta-data/spot/instance-action", h, 1)
      iex> body
      ~s({"action":"terminate","time":"2023-11-14T22:15:20Z"})

  A token expires after its TTL (`now_ms` is caller-supplied):

      iex> alias Smalt.Raid.ImdsSpotSim, as: Sim
      iex> s = Sim.new()
      iex> {%{body: tok}, s} =
      ...>   Sim.handle(s, "PUT", "/latest/api/token", [{"X-aws-ec2-metadata-token-ttl-seconds", "1"}], 0)
      iex> {r, _} = Sim.handle(s, "GET", "/latest/meta-data/spot/instance-action", [{"x-aws-ec2-metadata-token", tok}], 1_000)
      iex> r.status
      401
  """

  @token_path "/latest/api/token"
  @action_path "/latest/meta-data/spot/instance-action"
  @ttl_header "x-aws-ec2-metadata-token-ttl-seconds"
  @token_header "x-aws-ec2-metadata-token"
  @max_ttl_s 21_600

  @type headers :: [{String.t(), String.t()}]
  @type response :: %{status: 200 | 400 | 401 | 404 | 405, body: String.t(), headers: headers()}
  @type t :: %{
          seq: non_neg_integer(),
          tokens: %{String.t() => integer()},
          interruption: nil | %{time_ms: integer()}
        }

  @doc "Fresh simulator state: no tokens, no interruption."
  @spec new() :: t()
  def new, do: %{seq: 0, tokens: %{}, interruption: nil}

  @doc """
  Schedules the interruption notice: the instance-action `time` becomes
  `now_ms + notice_ms`. The notice is visible to token-bearing GETs from this call on.
  Returns the state unchanged for non-integer arguments.
  """
  @spec trigger_interruption(t(), integer(), integer()) :: t()
  def trigger_interruption(state, now_ms, notice_ms)
      when is_map(state) and is_integer(now_ms) and is_integer(notice_ms) and notice_ms >= 0,
      do: %{state | interruption: %{time_ms: now_ms + notice_ms}}

  def trigger_interruption(state, _now_ms, _notice_ms), do: state

  @doc "Clears a pending interruption notice (the instance-action answers 404 again)."
  @spec clear_interruption(t()) :: t()
  def clear_interruption(state), do: %{state | interruption: nil}

  @doc """
  Handles one request. Returns `{response, new_state}`; the state only changes when a token
  is minted. `now_ms` is the caller's clock in milliseconds.
  """
  @spec handle(t(), term(), term(), term(), term()) :: {response(), t()}
  def handle(state, method, path, headers, now_ms)
      when is_map(state) and is_binary(method) and is_binary(path) and is_list(headers) and
             is_integer(now_ms) do
    route(state, String.upcase(method), path, normalize(headers), now_ms)
  end

  def handle(state, _method, _path, _headers, _now_ms), do: {resp(400, "bad request"), state}

  defp route(state, "PUT", @token_path, hs, now_ms) do
    case parse_ttl(Map.get(hs, @ttl_header)) do
      {:ok, ttl_s} ->
        seq = state.seq + 1
        tok = "AQ" <> Base.url_encode64(:crypto.hash(:sha256, <<seq::64>>), padding: false)
        tokens = Map.put(state.tokens, tok, now_ms + ttl_s * 1_000)
        {resp(200, tok, [{"x-aws-ec2-metadata-token-ttl-seconds", Integer.to_string(ttl_s)}]),
         %{state | seq: seq, tokens: tokens}}

      :error ->
        {resp(400, "missing or invalid token ttl"), state}
    end
  end

  defp route(state, _m, @token_path, _hs, _now), do: {resp(405, "method not allowed"), state}

  defp route(state, "GET", @action_path, hs, now_ms) do
    cond do
      not valid_token?(state, Map.get(hs, @token_header), now_ms) ->
        {resp(401, "unauthorized"), state}

      state.interruption == nil ->
        {resp(404, "not found"), state}

      true ->
        {resp(200, action_body(state.interruption.time_ms), [{"content-type", "application/json"}]), state}
    end
  end

  defp route(state, _m, @action_path, _hs, _now), do: {resp(405, "method not allowed"), state}
  defp route(state, _m, _p, _hs, _now), do: {resp(404, "not found"), state}

  defp valid_token?(%{tokens: tokens}, tok, now_ms) when is_binary(tok) do
    case tokens do
      %{^tok => expires_ms} -> now_ms < expires_ms
      _ -> false
    end
  end

  defp valid_token?(_state, _tok, _now), do: false

  defp parse_ttl(v) when is_binary(v) do
    case Integer.parse(String.trim(v)) do
      {n, ""} when n >= 1 and n <= @max_ttl_s -> {:ok, n}
      _ -> :error
    end
  end

  defp parse_ttl(_), do: :error

  defp action_body(time_ms) do
    iso =
      case DateTime.from_unix(div(time_ms, 1_000), :second) do
        {:ok, dt} -> DateTime.to_iso8601(dt)
        {:error, _} -> "1970-01-01T00:00:00Z"
      end

    ~s({"action":"terminate","time":"#{iso}"})
  end

  defp normalize(headers) do
    for {k, v} <- headers, is_binary(k), is_binary(v), into: %{}, do: {String.downcase(k), v}
  end

  defp resp(status, body, headers \\ []), do: %{status: status, body: body, headers: headers}
end
