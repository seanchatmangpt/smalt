Code.require_file("raid_wire_server.exs", __DIR__)

defmodule Smalt.Raid.SovereignRaidDeleteTest do
  use ExUnit.Case, async: false

  alias Smalt.Raid.SovereignRaid
  alias Smalt.Raid.Test.{Fleet, WireServer}

  setup do
    root = Fleet.tmp_root("sovdel")
    fleet = Fleet.start(root)

    {:ok, raid} =
      SovereignRaid.start_link(
        backend: Smalt.Raid.WireHttpBackend,
        backend_opts: [endpoints: fleet.endpoints]
      )

    on_exit(fn ->
      Fleet.stop_all(fleet)
      File.rm_rf(root)
    end)

    %{fleet: fleet, raid: raid}
  end

  defp stored(fleet, cloud), do: WireServer.count_objects(Map.fetch!(fleet.servers, cloud), "#{cloud}.shard")

  test "delete surfaces partial_delete (not :not_found) and succeeds once the cloud returns",
       %{fleet: fleet, raid: raid} do
    assert {:ok, _} = SovereignRaid.put(raid, "pd", :crypto.strong_rand_bytes(512))
    fleet = Fleet.stop_cloud(fleet, :oci)

    assert {:error, {:partial_delete, [:oci]}} = SovereignRaid.delete(raid, "pd")
    assert "pd" in SovereignRaid.list(raid)
    assert stored(fleet, :aws) == 0
    assert stored(fleet, :oci) == 1

    fleet = Fleet.start_cloud(fleet, :oci)
    assert :ok = SovereignRaid.delete(raid, "pd")
    assert stored(fleet, :oci) == 0
    refute "pd" in SovereignRaid.list(raid)
    assert {:error, :not_found} = SovereignRaid.delete(raid, "pd")
  end

  test "delete_many continues past a failing cloud and reports failed clouds",
       %{fleet: fleet, raid: raid} do
    for k <- ["m1", "m2", "m3"], do: assert({:ok, _} = SovereignRaid.put(raid, k, :crypto.strong_rand_bytes(256)))
    fleet = Fleet.stop_cloud(fleet, :oci)

    assert {:error, {:partial_delete, [:oci]}} = SovereignRaid.delete_many(raid, ["m1", "m2", "m3"])
    # Best-effort: healthy clouds had every key's shard removed, not just the first key's.
    for cloud <- [:aws, :azure, :gcp], do: assert(stored(fleet, cloud) == 0)
    assert stored(fleet, :oci) == 3

    fleet = Fleet.start_cloud(fleet, :oci)
    assert :ok = SovereignRaid.delete_many(raid, ["m1", "m2", "m3"])
    assert stored(fleet, :oci) == 0
    assert SovereignRaid.list(raid) == []
  end

  test "delete_if reports partial_delete as a typed error", %{fleet: fleet, raid: raid} do
    assert {:ok, _} = SovereignRaid.put(raid, "di", :crypto.strong_rand_bytes(256))
    _ = Fleet.stop_cloud(fleet, :oci)

    assert {:error, {:partial_delete, [:oci]}} =
             SovereignRaid.delete_if(raid, "di", fn {:ok, _} -> :ok end)
  end

  test "delete_if with extras under a stopped cloud: puts land, partial delete typed, retry completes",
       %{fleet: fleet, raid: raid} do
    assert {:ok, _} = SovereignRaid.put(raid, "da", :crypto.strong_rand_bytes(256))
    assert {:ok, _} = SovereignRaid.put(raid, "db", :crypto.strong_rand_bytes(256))
    fleet = Fleet.stop_cloud(fleet, :oci)
    extra = :crypto.strong_rand_bytes(128)

    assert {:error, {:partial_delete, [:oci]}} =
             SovereignRaid.delete_if(raid, "da", fn {:ok, _} -> {:ok, [{"dc", extra}], ["db"]} end)

    # extra_puts were not dropped; keys whose delete failed stay listed.
    listed = SovereignRaid.list(raid)
    assert "da" in listed
    assert "db" in listed
    assert "dc" in listed
    # healthy clouds: da/db shards gone, dc shard present.
    assert stored(fleet, :aws) == 1
    assert stored(fleet, :oci) == 2

    fleet = Fleet.start_cloud(fleet, :oci)
    assert :ok = SovereignRaid.delete_many(raid, ["da", "db"])
    assert SovereignRaid.list(raid) == ["dc"]
    assert stored(fleet, :oci) == 0
    assert {:ok, ^extra} = SovereignRaid.get(raid, "dc")
  end

  test "delete_if aborts before any delete when an extra put is invalid", %{fleet: fleet, raid: raid} do
    assert {:ok, _} = SovereignRaid.put(raid, "dv", :crypto.strong_rand_bytes(256))

    assert {:error, :invalid_payload} =
             SovereignRaid.delete_if(raid, "dv", fn {:ok, _} -> {:ok, [{"x", 5}], []} end)

    assert SovereignRaid.list(raid) == ["dv"]
    for cloud <- [:aws, :azure, :gcp, :oci], do: assert(stored(fleet, cloud) == 1)
  end

  test "delete_if on a never-existing key is not_found and applies no extras", %{fleet: fleet, raid: raid} do
    assert {:ok, _} = SovereignRaid.put(raid, "keep", :crypto.strong_rand_bytes(64))

    assert {:error, :not_found} =
             SovereignRaid.delete_if(raid, "ghost", fn :not_found ->
               {:ok, [{"side", "effect"}], ["keep"]}
             end)

    assert SovereignRaid.list(raid) == ["keep"]
    for cloud <- [:aws, :azure, :gcp, :oci], do: assert(stored(fleet, cloud) == 1)
  end

  test "delete on a never-existing key is not_found", %{raid: raid} do
    assert {:error, :not_found} = SovereignRaid.delete(raid, "never-existed")
  end

  test "delete_many ignores missing keys and still deletes present ones", %{fleet: fleet, raid: raid} do
    assert {:ok, _} = SovereignRaid.put(raid, "p1", :crypto.strong_rand_bytes(64))
    assert :ok = SovereignRaid.delete_many(raid, ["missing-1", "p1", "missing-2"])
    assert SovereignRaid.list(raid) == []
    for cloud <- [:aws, :azure, :gcp, :oci], do: assert(stored(fleet, cloud) == 0)
    assert :ok = SovereignRaid.delete_many(raid, ["missing-1"])
  end
end
