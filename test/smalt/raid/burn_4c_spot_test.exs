Code.require_file("raid_wire_server.exs", __DIR__)

defmodule Smalt.Raid.Burn4cSpotTest do
  use ExUnit.Case, async: false

  alias Smalt.Raid.{MdsStore, SpotWriter, WireHttpBackend}
  alias Smalt.Raid.Test.{Fleet, ImdsServer, WireServer}

  @moduletag timeout: 120_000
  @clouds [:aws, :azure, :gcp, :oci]
  # Liveness bound for observable polls (not a latency fence).
  @poll_deadline_ms 5_000
  # Ratio fence: a degraded write may cost at most this multiple of the healthy baseline write.
  @resume_ratio 10
  @baseline_writes 5

  defp payload(tx), do: :crypto.hash(:sha256, tx) |> :binary.copy(8)

  setup do
    root = Fleet.tmp_root("spot")
    fleet = Fleet.start(root)

    imds =
      Map.new(@clouds, fn c ->
        {:ok, srv} = ImdsServer.start()
        {c, srv}
      end)

    on_exit(fn ->
      Fleet.stop_all(fleet)
      Enum.each(imds, fn {_, s} -> ImdsServer.stop(s) end)
      File.rm_rf(root)
    end)

    {:ok, writer} =
      SpotWriter.start_link(
        backend_opts: [endpoints: fleet.endpoints],
        imds: Map.new(imds, fn {c, s} -> {c, ImdsServer.url(s)} end),
        poll_ms: 10
      )

    %{fleet: fleet, imds: imds, writer: writer}
  end

  test "unsignalled cloud kill: sub-4 ack marks stripe pending and restart heals it",
       %{fleet: fleet, writer: writer} do
    {:ok, bs} = WireHttpBackend.init(endpoints: fleet.endpoints)
    fleet = Fleet.stop_cloud(fleet, :gcp)

    tx = "tx-unsignalled-kill"
    assert {:ok, :written} = SpotWriter.write(writer, tx, payload(tx))
    status = SpotWriter.status(writer)
    assert status.down == [], "no IMDS signal was raised"
    assert status.pending == 1, "3-of-4 ack must leave the stripe pending heal"

    _fleet = Fleet.start_cloud(fleet, :gcp)

    healed = Fleet.until(fn -> SpotWriter.status(writer).pending == 0 end, @poll_deadline_ms)
    assert healed != :timeout, "stripe written with a silently dead cloud was never healed"
    assert {:ok, :healthy} = MdsStore.verify(WireHttpBackend, bs, tx)
    assert {:ok, payload(tx)} == SpotWriter.read(writer, tx)
  end

  test "quorum below k is refused with a typed error", %{fleet: fleet} do
    {:ok, bs} = WireHttpBackend.init(endpoints: fleet.endpoints)

    assert {:error, {:invalid_quorum, 0xE50A}} =
             MdsStore.put(WireHttpBackend, bs, "q-key", "data", k: 3, quorum: 2)

    Process.flag(:trap_exit, true)

    assert {:error, {:invalid_quorum, 0xE50A}} =
             SpotWriter.start_link(backend_opts: [endpoints: fleet.endpoints], k: 3, quorum: 1)
  end

  test "IMDS preempt on each cloud: degraded write stays within a ratio of baseline, no drops, no duplicates",
       %{fleet: fleet, imds: imds, writer: writer} do
    kills = System.get_env("OMNIBUS_SPOT_KILLS", "16") |> String.to_integer()
    {:ok, bs} = WireHttpBackend.init(endpoints: fleet.endpoints)

    # Healthy-cloud baseline: min-of-N write latency (microseconds) on distinct txids.
    base_txids = for j <- 1..@baseline_writes, do: "tx-base-#{j}"

    baseline_us =
      base_txids
      |> Enum.map(fn tx ->
        {us, res} = :timer.tc(fn -> SpotWriter.write(writer, tx, payload(tx)) end)
        assert {:ok, :written} = res
        us
      end)
      |> Enum.min()

    {fleet, txids} =
      Enum.reduce(0..(kills - 1), {fleet, base_txids}, fn n, {fleet, txids} ->
        cloud = Enum.at(@clouds, rem(n, 4))
        pre = for j <- 0..2, do: "tx-#{n}-pre-#{j}"
        post = for j <- 0..4, do: "tx-#{n}-post-#{j}"

        for tx <- pre, do: assert({:ok, :written} = SpotWriter.write(writer, tx, payload(tx)))

        # Simulated IMDS preempt notice, then the instance really goes away.
        ImdsServer.set(imds[cloud], true)
        fleet = Fleet.stop_cloud(fleet, cloud)

        assert Fleet.until(fn -> cloud in SpotWriter.status(writer).down end, @poll_deadline_ms) != :timeout,
               "writer never marked #{cloud} down"

        [first | rest] = post
        {write_us, res} = :timer.tc(fn -> SpotWriter.write(writer, first, payload(first)) end)
        assert {:ok, :written} = res

        assert write_us <= baseline_us * @resume_ratio,
               "degraded write took #{write_us} us (> #{@resume_ratio}x healthy baseline #{baseline_us} us)"

        for tx <- rest, do: assert({:ok, :written} = SpotWriter.write(writer, tx, payload(tx)))

        # Replay after the kill: idempotent, no duplicate write.
        assert {:ok, :duplicate} = SpotWriter.write(writer, first, payload(first))

        # Cloud returns; writer heals degraded stripes back to 4 shards.
        fleet = Fleet.start_cloud(fleet, cloud)
        ImdsServer.set(imds[cloud], false)

        healed =
          Fleet.until(
            fn ->
              s = SpotWriter.status(writer)
              s.down == [] and s.pending == 0
            end,
            @poll_deadline_ms
          )

        assert healed != :timeout, "stripes written during #{cloud} outage were not healed"
        {fleet, txids ++ pre ++ post}
      end)

    unique = Enum.uniq(txids)
    assert length(unique) == length(txids)
    assert SpotWriter.committed(writer) |> Enum.sort() == Enum.sort(unique)
    assert SpotWriter.status(writer).committed == length(unique)

    for tx <- unique do
      assert {:ok, payload(tx)} == SpotWriter.read(writer, tx)
      assert {:ok, :healthy} = MdsStore.verify(WireHttpBackend, bs, tx)
    end

    # Exactly one shard per transaction per cloud on disk: nothing dropped, nothing duplicated.
    for cloud <- @clouds do
      assert WireServer.count_objects(fleet.servers[cloud], "#{cloud}.shard") == length(unique)
    end
  end
end
