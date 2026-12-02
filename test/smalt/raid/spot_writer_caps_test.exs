defmodule Smalt.Raid.SpotWriterCapsTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog
  import SmaltTest.AssertEventually, only: [assert_eventually: 2]

  alias Smalt.Raid.SpotWriter

  # Hand-written real backend over the in-memory backend with Agent-held fault flags
  # (%{drop: [cloud], fail: [cloud]}); same shape as SpotWriterFixTest.FlagBackend.
  defmodule FlagBackend do
    @behaviour Smalt.Raid.L14StripeBackend

    alias Smalt.Raid.L14MemoryBackend, as: Mem

    @impl true
    def init(opts) do
      {:ok, inner} = Mem.init([])
      {:ok, %{inner: inner, flags: Keyword.fetch!(opts, :flags)}}
    end

    @impl true
    def put_shard(%{flags: flags, inner: i} = st, key, cloud, bin) do
      f = Agent.get(flags, & &1)

      cond do
        cloud in f.fail -> {:error, :shard_down}
        cloud in f.drop -> {:ok, st}
        true -> with {:ok, i2} <- Mem.put_shard(i, key, cloud, bin), do: {:ok, %{st | inner: i2}}
      end
    end

    @impl true
    def get_shard(st, key, cloud), do: Mem.get_shard(st.inner, key, cloud)

    @impl true
    def put_meta(st, key, meta), do: with({:ok, i2} <- Mem.put_meta(st.inner, key, meta), do: {:ok, %{st | inner: i2}})

    @impl true
    def get_meta(st, key), do: Mem.get_meta(st.inner, key)

    @impl true
    def delete_key(st, key), do: with({:ok, i2} <- Mem.delete_key(st.inner, key), do: {:ok, %{st | inner: i2}})

    @impl true
    def list_keys(st), do: Mem.list_keys(st.inner)
  end

  # Telemetry handlers run in the emitting process, so `self()` is the writer pid: events from
  # other (async) tests' writers are filtered out.
  def handle_event(event, measurements, meta, {owner, writer}) do
    if self() == writer, do: send(owner, {List.last(event), measurements, meta})
  end

  defp attach_events(writer, names) do
    id = {__MODULE__, make_ref()}

    events = for name <- names, do: [:smalt, :raid, :spot_writer, name]
    :ok = :telemetry.attach_many(id, events, &__MODULE__.handle_event/4, {self(), writer})
    on_exit(fn -> :telemetry.detach(id) end)
  end

  defp start(extra) do
    flags = start_supervised!({Agent, fn -> %{drop: [], fail: []} end}, id: make_ref())

    pid =
      start_supervised!(
        {SpotWriter, [backend: FlagBackend, backend_opts: [flags: flags], k: 2, quorum: 3] ++ extra},
        id: make_ref()
      )

    {pid, flags}
  end

  test "committed set is capped; oldest evicted with typed telemetry" do
    {pid, _} = start(max_retained: 3)
    attach_events(pid, [:evicted])

    for n <- 1..5, do: assert({:ok, :written} = SpotWriter.write(pid, "tx-#{n}", "p#{n}"))

    assert Enum.sort(SpotWriter.committed(pid)) == ["tx-3", "tx-4", "tx-5"]
    assert %{committed: 3, evicted: 2, evicted_committed: 2, evicted_abandoned: 0} = SpotWriter.status(pid)

    assert_receive {:evicted, %{count: 1}, %{set: :committed, txid: "tx-1"}}, 1_000
    assert_receive {:evicted, %{count: 1}, %{set: :committed, txid: "tx-2"}}, 1_000

    # GenServer.call is the barrier: any further eviction would have been emitted (and counted)
    # before this reply, so an unchanged total proves no extra evictions.
    assert SpotWriter.committed(pid) |> length() == 3
    assert %{evicted: 2} = SpotWriter.status(pid)
    refute_received {:evicted, _, _}
  end

  test "idempotency holds for retained and evicted ids (durable state decides)" do
    {pid, _} = start(max_retained: 2)

    for n <- 1..4, do: assert({:ok, :written} = SpotWriter.write(pid, "tx-#{n}", "p#{n}"))

    # retained ids
    assert {:ok, :duplicate} = SpotWriter.write(pid, "tx-4", "p4")
    assert {:error, :txid_conflict} = SpotWriter.write(pid, "tx-3", "other")

    # evicted ids: still deduped / conflicting, and the dup re-enters the retained set
    assert {:ok, :duplicate} = SpotWriter.write(pid, "tx-1", "p1")
    assert {:error, :txid_conflict} = SpotWriter.write(pid, "tx-2", "other")
    assert {:ok, "p1"} = SpotWriter.read(pid, "tx-1")
    assert "tx-1" in SpotWriter.committed(pid)
    assert %{committed: 2} = SpotWriter.status(pid)
  end

  test "re-writing a retained id does not refresh its eviction order or double count" do
    {pid, _} = start(max_retained: 2)

    assert {:ok, :written} = SpotWriter.write(pid, "a", "pa")
    assert {:ok, :written} = SpotWriter.write(pid, "b", "pb")
    assert {:ok, :duplicate} = SpotWriter.write(pid, "a", "pa")
    assert %{committed: 2, evicted: 0} = SpotWriter.status(pid)

    assert {:ok, :written} = SpotWriter.write(pid, "c", "pc")
    # insertion order, not recency: "a" went first
    assert Enum.sort(SpotWriter.committed(pid)) == ["b", "c"]
  end

  test "abandoned map is capped with the same oldest-first eviction" do
    {pid, flags} = start(poll_ms: 2, max_heal_attempts: 50, max_abandoned: 2)
    attach_events(pid, [:evicted])

    capture_log(fn ->
      # aws/azure/gcp ack but store nothing, oci refuses: permanent :insufficient_shards.
      Agent.update(flags, fn f -> %{f | drop: [:aws, :azure, :gcp], fail: [:oci]} end)

      for n <- 1..3 do
        tx = "perm-#{n}"
        assert {:ok, :written} = SpotWriter.write(pid, tx, "payload-#{n}")
        assert_eventually(fn -> Map.has_key?(SpotWriter.abandoned(pid), tx) end, timeout: 5_000, interval: 5)
      end
    end)

    assert %{"perm-2" => {:heal_abandoned, :insufficient_shards, 1}, "perm-3" => _} = abandoned = SpotWriter.abandoned(pid)
    assert map_size(abandoned) == 2
    assert %{abandoned: 2, evicted: 1, evicted_abandoned: 1, evicted_committed: 0} = SpotWriter.status(pid)
    refute Map.has_key?(abandoned, "perm-1")
    assert_receive {:evicted, %{count: 1}, %{set: :abandoned, txid: "perm-1"}}, 1_000
  end

  test "abandon -> evict -> late write of the same txid is written, leaves abandoned, readable" do
    {pid, flags} = start(poll_ms: 2, max_heal_attempts: 50, max_abandoned: 1)

    capture_log(fn ->
      Agent.update(flags, fn f -> %{f | drop: [:aws, :azure, :gcp], fail: [:oci]} end)

      for tx <- ["perm-1", "perm-2"] do
        assert {:ok, :written} = SpotWriter.write(pid, tx, "payload-" <> tx)
        assert_eventually(fn -> Map.has_key?(SpotWriter.abandoned(pid), tx) end, timeout: 5_000, interval: 5)
      end
    end)

    # perm-2 evicted perm-1 (cap 1)
    assert [{"perm-2", _}] = Map.to_list(SpotWriter.abandoned(pid))

    # backend recovers; the late write redoes the torn stripe
    Agent.update(flags, fn f -> %{f | drop: [], fail: []} end)
    assert {:ok, :written} = SpotWriter.write(pid, "perm-1", "payload-perm-1")

    refute Map.has_key?(SpotWriter.abandoned(pid), "perm-1")
    assert {:ok, "payload-perm-1"} = SpotWriter.read(pid, "perm-1")
  end

  test "pending is capped; a new heal at the cap is refused with typed telemetry" do
    # fail oci: 3 of 4 clouds ack (quorum 3) so each stripe is under-replicated -> pending.
    # poll_ms 1_000 keeps backoff at 1s so the first entry stays pending for the whole test.
    {pid, flags} = start(poll_ms: 1_000, max_pending: 1)
    attach_events(pid, [:heal_dropped])
    Agent.update(flags, fn f -> %{f | fail: [:oci]} end)

    assert {:ok, :written} = SpotWriter.write(pid, "a", "pa")
    assert {:ok, :written} = SpotWriter.write(pid, "b", "pb")

    assert %{pending: 1, committed: 2} = SpotWriter.status(pid)
    assert_receive {:heal_dropped, %{count: 1}, %{txid: "b", pending: 1}}, 1_000
    refute_received {:heal_dropped, _, _}
  end

  test "invalid :max_abandoned / :max_pending refuse to start" do
    Process.flag(:trap_exit, true)
    assert {:error, :invalid_max_abandoned} = SpotWriter.start_link(max_abandoned: 0, backend_opts: [])
    assert {:error, :invalid_max_pending} = SpotWriter.start_link(max_pending: -1, backend_opts: [])
  end

  test "invalid :max_retained refuses to start" do
    Process.flag(:trap_exit, true)
    assert {:error, :invalid_max_retained} = SpotWriter.start_link(max_retained: 0, backend_opts: [])
    assert {:error, :invalid_max_retained} = SpotWriter.start_link(max_retained: :many, backend_opts: [])
  end
end
