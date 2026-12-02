Code.require_file("raid_wire_server.exs", __DIR__)

defmodule Smalt.Raid.Burn4cPartitionTest do
  use ExUnit.Case, async: false

  alias Smalt.Raid.{MdsCodec, MdsStore, WireHttpBackend}
  alias Smalt.Raid.Test.Fleet

  @clouds [:aws, :azure, :gcp, :oci]

  setup do
    root = Fleet.tmp_root("part")
    fleet = Fleet.start(root)
    {:ok, bs} = WireHttpBackend.init(endpoints: fleet.endpoints)

    on_exit(fn ->
      Fleet.stop_all(fleet)
      File.rm_rf(root)
    end)

    %{fleet: fleet, bs: bs}
  end

  defp expected_digest(payload, k) do
    {:ok, stripe} = MdsCodec.encode(payload, k)

    @clouds
    |> Enum.with_index()
    |> Map.new(fn {cloud, i} -> {cloud, Base.encode16(stripe.shard_hashes[i], case: :lower)} end)
  end

  test "2+2 partition: either minority side refuses 0xE50A; after heal digests converge",
       %{fleet: fleet, bs: bs} do
    payload = :crypto.strong_rand_bytes(2_048)
    be = WireHttpBackend

    for {side_down, key} <- [{[:gcp, :oci], "split-a"}, {[:aws, :azure], "split-b"}] do
      fleet = Enum.reduce(side_down, fleet, &Fleet.stop_cloud(&2, &1))

      assert {:error, {:partition_refused, 0xE50A}} = MdsStore.put(be, bs, key, payload, k: 2, quorum: 3)
      # Refused write left no committed stripe behind.
      assert :error = be.get_meta(bs, key)
      assert {:error, :not_found} = MdsStore.get(be, bs, key)

      fleet = Enum.reduce(side_down, fleet, &Fleet.start_cloud(&2, &1))
      assert {:ok, _, _} = MdsStore.put(be, bs, key, payload, k: 2, quorum: 3)
      assert MdsStore.digest(be, bs, key) == expected_digest(payload, 2)
      assert {:ok, ^payload} = MdsStore.get(be, bs, key)
      assert {:ok, :healthy} = MdsStore.verify(be, bs, key)
      _ = fleet
    end
  end

  test "3+1 partition: majority writes, minority cloud lags, scrub after heal converges",
       %{fleet: fleet, bs: bs} do
    payload = :crypto.strong_rand_bytes(4_000)
    be = WireHttpBackend
    key = "majority"

    fleet = Fleet.stop_cloud(fleet, :oci)
    assert {:ok, _, _} = MdsStore.put(be, bs, key, payload, k: 2, quorum: 3)
    assert %{oci: :missing} = digest = MdsStore.digest(be, bs, key)
    refute digest.aws == :missing
    assert {:ok, ^payload} = MdsStore.get(be, bs, key)

    _fleet = Fleet.start_cloud(fleet, :oci)
    assert {:ok, {:degraded, [3]}} = MdsStore.verify(be, bs, key)
    assert {:ok, _, [3]} = MdsStore.scrub(be, bs, key)
    assert MdsStore.digest(be, bs, key) == expected_digest(payload, 2)
    assert {:ok, :healthy} = MdsStore.verify(be, bs, key)
  end
end
