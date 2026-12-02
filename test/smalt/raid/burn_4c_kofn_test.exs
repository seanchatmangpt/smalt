Code.require_file("raid_wire_server.exs", __DIR__)

defmodule Smalt.Raid.Burn4cKofnTest do
  @moduledoc """
  k-of-n boundary over four real wire servers: a stripe with k data shards survives
  exactly `4 - k` cloud blackouts and fails closed (`:insufficient_shards`) beyond that;
  a write below quorum is refused with the typed 0xE50A error. Each negative is paired
  with its positive on the same stripe. Faults are real listener kills/restarts.
  """
  use ExUnit.Case, async: false

  alias Smalt.Raid.{MdsStore, WireHttpBackend}
  alias Smalt.Raid.Test.Fleet

  @moduletag timeout: 120_000

  @be WireHttpBackend

  setup do
    root = Fleet.tmp_root("kofn")
    fleet = Fleet.start(root)
    {:ok, bs} = WireHttpBackend.init(endpoints: fleet.endpoints)
    holder = %{fleet: fleet}
    on_exit(fn -> Fleet.stop_all(holder.fleet); File.rm_rf(root) end)
    %{fleet: fleet, bs: bs}
  end

  defp payload(tag, size) do
    seed = :crypto.hash(:sha256, tag)
    binary_part(:binary.copy(seed, div(size, 32) + 1), 0, size)
  end

  defp put!(bs, key, data, k) do
    {:ok, _, _} = MdsStore.put(@be, bs, key, data, k: k, quorum: 4, check_existing: false)
  end

  defp down(fleet, clouds), do: Enum.reduce(clouds, fleet, &Fleet.stop_cloud(&2, &1))
  defp up(fleet, clouds), do: Enum.reduce(clouds, fleet, &Fleet.start_cloud(&2, &1))

  test "(a) k=3: 2 clouds down is insufficient_shards; restoring them reads byte-identical",
       %{fleet: fleet, bs: bs} do
    data = payload("a", 777)
    put!(bs, "kofn-a", data, 3)

    fleet = down(fleet, [:aws, :azure])
    assert {:error, :insufficient_shards} = MdsStore.get(@be, bs, "kofn-a")

    _fleet = up(fleet, [:aws, :azure])
    assert {:ok, ^data} = MdsStore.get(@be, bs, "kofn-a")
  end

  test "(b) k=2: 3 clouds down is insufficient_shards; one restored cloud makes it readable",
       %{fleet: fleet, bs: bs} do
    data = payload("b", 513)
    put!(bs, "kofn-b", data, 2)

    fleet = down(fleet, [:aws, :azure, :gcp])
    assert {:error, :insufficient_shards} = MdsStore.get(@be, bs, "kofn-b")

    # positive: with 2 clouds up (oci + restored aws) k=2 reconstructs.
    _fleet = up(fleet, [:aws])
    assert {:ok, ^data} = MdsStore.get(@be, bs, "kofn-b")
  end

  test "(c) k=2 survives every 2-cloud blackout; k=3 survives every 1-cloud blackout",
       %{fleet: fleet, bs: bs} do
    d2 = payload("c2", 1_001)
    d3 = payload("c3", 1_003)
    put!(bs, "kofn-c2", d2, 2)
    put!(bs, "kofn-c3", d3, 3)

    clouds = Fleet.clouds()
    pairs = for a <- clouds, b <- clouds, a < b, do: [a, b]

    fleet =
      Enum.reduce(pairs, fleet, fn pair, fleet ->
        fleet = down(fleet, pair)
        assert {:ok, ^d2} = MdsStore.get(@be, bs, "kofn-c2"), "k=2 down=#{inspect(pair)}"
        up(fleet, pair)
      end)

    _fleet =
      Enum.reduce(clouds, fleet, fn c, fleet ->
        fleet = down(fleet, [c])
        assert {:ok, ^d3} = MdsStore.get(@be, bs, "kofn-c3"), "k=3 down=#{c}"
        up(fleet, [c])
      end)
  end

  test "(d) write below quorum is refused 0xE50A and leaves no stripe; at quorum it succeeds",
       %{fleet: fleet, bs: bs} do
    data = payload("d", 640)
    code = MdsStore.partition_code()
    assert code == 0xE50A

    fleet = down(fleet, [:gcp, :oci])

    # quorum 3 with only 2 clouds reachable: typed refusal, rolled back.
    assert {:error, {:partition_refused, ^code}} =
             MdsStore.put(@be, bs, "kofn-d", data, k: 2, quorum: 3)

    fleet = up(fleet, [:gcp, :oci])
    assert {:error, :not_found} = MdsStore.get(@be, bs, "kofn-d")

    # positive: all four reachable, quorum 3 acks and the payload reads back.
    assert {:ok, _, _} = MdsStore.put(@be, bs, "kofn-d", data, k: 2, quorum: 3)
    assert {:ok, ^data} = MdsStore.get(@be, bs, "kofn-d")

    # positive at the boundary: 2 down, quorum 2 is satisfied.
    fleet = down(fleet, [:gcp, :oci])
    assert {:ok, _, _} = MdsStore.put(@be, bs, "kofn-d2", data, k: 2, quorum: 2)
    _fleet = up(fleet, [:gcp, :oci])
  end
end
