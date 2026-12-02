defmodule Smalt.Raid.SpotWriterFixTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog
  import SmaltTest.AssertEventually, only: [assert_eventually: 2]

  alias Smalt.Raid.SpotWriter

  # Hand-written real backend over the in-memory backend. Fault flags live in an Agent so a
  # test can flip them while the writer runs:
  #   %{drop: [cloud], fail: [cloud]}
  # `drop` acknowledges the shard write but silently stores nothing (torn commit);
  # `fail` returns {:error, :shard_down} for that cloud.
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
        cloud in f.fail ->
          {:error, :shard_down}

        cloud in f.drop ->
          {:ok, st}

        true ->
          with {:ok, i2} <- Mem.put_shard(i, key, cloud, bin), do: {:ok, %{st | inner: i2}}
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

  defp start(extra \\ []) do
    flags = start_supervised!({Agent, fn -> %{drop: [], fail: []} end}, id: make_ref())

    pid =
      start_supervised!(
        {SpotWriter, [backend: FlagBackend, backend_opts: [flags: flags], k: 2, quorum: 3] ++ extra},
        id: make_ref()
      )

    {pid, flags}
  end

  defp set(flags, key, val), do: Agent.update(flags, &Map.put(&1, key, val))

  test "same txid with a different checksum is a typed conflict, not a duplicate" do
    {pid, _} = start()

    assert {:ok, :written} = SpotWriter.write(pid, "tx-c", "first")
    assert {:error, :txid_conflict} = SpotWriter.write(pid, "tx-c", "second")
    assert {:ok, :duplicate} = SpotWriter.write(pid, "tx-c", "first")
    assert {:ok, "first"} = SpotWriter.read(pid, "tx-c")
  end

  test "torn commit (meta present, fewer than k verifiable shards) is redone, not a duplicate" do
    {pid, flags} = start()

    set(flags, :drop, [:aws, :azure, :gcp])
    assert {:ok, :written} = SpotWriter.write(pid, "tx-torn", "payload-torn")
    assert {:error, :insufficient_shards} = SpotWriter.read(pid, "tx-torn")

    set(flags, :drop, [])
    assert {:ok, :written} = SpotWriter.write(pid, "tx-torn", "payload-torn")
    assert {:ok, "payload-torn"} = SpotWriter.read(pid, "tx-torn")
    assert {:ok, :duplicate} = SpotWriter.write(pid, "tx-torn", "payload-torn")
  end

  test "status/committed/read accept explicit timeouts" do
    {pid, _} = start()
    assert {:ok, :written} = SpotWriter.write(pid, "tx-t", "p", 5_000)
    assert %{committed: 1, abandoned: 0} = SpotWriter.status(pid, 1_000)
    assert ["tx-t"] = SpotWriter.committed(pid, 1_000)
    assert {:ok, "p"} = SpotWriter.read(pid, "tx-t", 1_000)
    assert %{} == SpotWriter.abandoned(pid, 1_000)
  end

  test "an IMDS endpoint that never answers does not block the writer" do
    {:ok, lsock} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
    {:ok, port} = :inet.port(lsock)
    on_exit(fn -> :gen_tcp.close(lsock) end)

    {pid, _} = start(imds: %{aws: "http://127.0.0.1:#{port}"}, poll_ms: 5)

    # Each probe holds its Task for up to the 500 ms request timeout; calls with a 150 ms
    # budget must keep answering while probes are in flight.
    for _ <- 1..5 do
      assert %{down: []} = SpotWriter.status(pid, 150)
      assert {:ok, :written} = SpotWriter.write(pid, "tx-#{System.unique_integer([:positive])}", "p", 150)
    end
  end

  test "transient heal failures are capped and abandoned with a typed reason, logged and telemetered" do
    id = {__MODULE__, make_ref()}
    me = self()

    :telemetry.attach(
      id,
      [:smalt, :raid, :spot_writer, :heal_abandoned],
      fn _event, measurements, meta, _ -> send(me, {:heal_abandoned, measurements, meta}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(id) end)

    {pid, flags} = start(poll_ms: 2, max_heal_attempts: 3)

    log =
      capture_log(fn ->
        # oci never accepts a shard: 3 of 4 acked meets quorum, stripe stays under-replicated.
        set(flags, :fail, [:oci])
        assert {:ok, :written} = SpotWriter.write(pid, "tx-heal", "payload-heal")

        assert_eventually(fn -> SpotWriter.status(pid).abandoned == 1 end, timeout: 5_000, interval: 5)
      end)

    assert %{pending: 0} = SpotWriter.status(pid)
    assert %{"tx-heal" => {:heal_abandoned, {:max_attempts, _}, 3}} = SpotWriter.abandoned(pid)
    assert log =~ "heal_abandoned"
    assert_receive {:heal_abandoned, %{attempts: 3}, %{txid: "tx-heal"}}, 1_000
    # abandoned stripe is still readable from its 3 clean shards
    assert {:ok, "payload-heal"} = SpotWriter.read(pid, "tx-heal")
  end

  test "permanent heal errors (stripe lost) are abandoned on the first attempt" do
    {pid, flags} = start(poll_ms: 2, max_heal_attempts: 50)

    capture_log(fn ->
      # aws/azure/gcp ack but store nothing, oci refuses: meta exists, zero clean shards,
      # so scrub fails with :insufficient_shards, which retrying can never fix.
      set(flags, :drop, [:aws, :azure, :gcp])
      set(flags, :fail, [:oci])
      assert {:ok, :written} = SpotWriter.write(pid, "tx-perm", "payload-perm")

      assert_eventually(fn -> SpotWriter.status(pid).abandoned == 1 end, timeout: 5_000, interval: 5)
    end)

    assert %{pending: 0} = SpotWriter.status(pid)
    assert %{"tx-perm" => {:heal_abandoned, :insufficient_shards, 1}} = SpotWriter.abandoned(pid)
  end
end
