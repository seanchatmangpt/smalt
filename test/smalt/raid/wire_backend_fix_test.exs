Code.require_file("raid_wire_server.exs", __DIR__)

defmodule Smalt.Raid.WireBackendFixTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Smalt.Raid.{MdsStore, WireHttpBackend}
  alias Smalt.Raid.Test.{Fleet, WireServer}

  # Hand-written real L14StripeBackend over the real wire backend whose delete_key
  # (and optionally put_meta) fail with a typed error: reaches the rollback_failed /
  # orphaned_shards branches of MdsStore without faking any collaborator's state.
  defmodule FailingCleanup do
    @behaviour Smalt.Raid.L14StripeBackend
    alias Smalt.Raid.WireHttpBackend, as: W

    defdelegate init(opts), to: W
    defdelegate put_shard(st, key, cloud, bin), to: W
    defdelegate get_shard(st, key, cloud), to: W
    defdelegate get_meta(st, key), to: W
    defdelegate list_keys(st), to: W

    def put_meta(st, key, meta) do
      if Process.get(:fail_meta), do: {:error, :meta_down}, else: W.put_meta(st, key, meta)
    end

    def delete_key(_st, _key), do: {:error, {:partial_delete, [:aws]}}
  end

  @clouds [:aws, :azure, :gcp, :oci]

  setup do
    root = Fleet.tmp_root("wbfix")
    fleet = Fleet.start(root)
    {:ok, bs} = WireHttpBackend.init(endpoints: fleet.endpoints)

    on_exit(fn ->
      Fleet.stop_all(fleet)
      File.rm_rf(root)
    end)

    %{fleet: fleet, bs: bs}
  end

  defp stored(fleet, cloud, suffix), do: WireServer.count_objects(Map.fetch!(fleet.servers, cloud), suffix)

  test "delete_key reports the clouds that failed to delete and keeps the key listed",
       %{fleet: fleet, bs: bs} do
    payload = :crypto.strong_rand_bytes(1_024)
    assert {:ok, bs, _} = MdsStore.put(WireHttpBackend, bs, "pd-key", payload, k: 2, quorum: 3)
    assert "pd-key" in WireHttpBackend.list_keys(bs)

    fleet = Fleet.stop_cloud(fleet, :oci)

    assert {:error, {:partial_delete, [:oci]}} = WireHttpBackend.delete_key(bs, "pd-key")
    for cloud <- [:aws, :azure, :gcp], do: assert(stored(fleet, cloud, "#{cloud}.shard") == 0)
    # The oci shard survives because that cloud was unreachable.
    assert stored(fleet, :oci, "oci.shard") == 1
    assert "pd-key" in WireHttpBackend.list_keys(bs)

    fleet = Fleet.start_cloud(fleet, :oci)
    assert {:ok, bs2} = WireHttpBackend.delete_key(bs, "pd-key")
    assert stored(fleet, :oci, "oci.shard") == 0
    refute "pd-key" in WireHttpBackend.list_keys(bs2)
  end

  test "delete_key/3 scopes deletion to the named clouds", %{fleet: fleet, bs: bs} do
    assert {:ok, bs, _} = MdsStore.put(WireHttpBackend, bs, "scoped", :crypto.strong_rand_bytes(512), k: 2, quorum: 3)
    fleet = Fleet.stop_cloud(fleet, :oci)

    assert {:ok, _} = WireHttpBackend.delete_key(bs, "scoped", clouds: [:aws, :azure])
    assert stored(fleet, :aws, "aws.shard") == 0
    assert stored(fleet, :azure, "azure.shard") == 0
    assert stored(fleet, :gcp, "gcp.shard") == 1
  end

  test "sub-quorum put on a real partition still refuses cleanly (scoped rollback)",
       %{fleet: fleet, bs: bs} do
    fleet = Enum.reduce([:gcp, :oci], fleet, &Fleet.stop_cloud(&2, &1))

    assert {:error, {:partition_refused, 0xE50A}} =
             MdsStore.put(WireHttpBackend, bs, "clean-refuse", :crypto.strong_rand_bytes(256), k: 2, quorum: 3)

    assert stored(fleet, :aws, "aws.shard") == 0
    assert stored(fleet, :azure, "azure.shard") == 0
  end

  test "failed rollback after a sub-quorum put surfaces rollback_failed", %{fleet: fleet, bs: bs} do
    _ = Enum.reduce([:gcp, :oci], fleet, &Fleet.stop_cloud(&2, &1))

    assert {:error, {:partition_refused, 0xE50A, {:rollback_failed, {:partial_delete, [:aws]}}}} =
             MdsStore.put(FailingCleanup, bs, "rb-fail", :crypto.strong_rand_bytes(256), k: 2, quorum: 3)
  end

  test "meta failure with failed cleanup surfaces orphaned_shards", %{bs: bs} do
    Process.put(:fail_meta, true)

    assert {:error, {:orphaned_shards, :meta_down, {:rollback_failed, {:partial_delete, [:aws]}}}} =
             MdsStore.put(FailingCleanup, bs, "orphan", :crypto.strong_rand_bytes(256), k: 2, quorum: 3)
  after
    Process.delete(:fail_meta)
  end

  test "put_meta honours caller-supplied existed? on quorum failure", %{fleet: fleet, bs: bs} do
    assert {:ok, bs, _} = MdsStore.put(WireHttpBackend, bs, "existed", :crypto.strong_rand_bytes(512), k: 2, quorum: 3)
    fleet = Enum.reduce([:azure, :gcp, :oci], fleet, &Fleet.stop_cloud(&2, &1))
    meta = %{version: System.os_time(:nanosecond)}

    # Caller says the key existed: rollback must leave the aws shard alone.
    assert {:error, {:partition_refused, 0xE50A}} = WireHttpBackend.put_meta(bs, "existed", meta, existed?: true)
    assert stored(fleet, :aws, "aws.shard") == 1

    # Caller says it did not: the failed write rolls the key's objects back.
    assert {:error, {:partition_refused, 0xE50A}} = WireHttpBackend.put_meta(bs, "existed", meta, existed?: false)
    assert stored(fleet, :aws, "aws.shard") == 0
  end

  test "dropped shard writes are logged with cloud and reason", %{fleet: fleet, bs: bs} do
    fleet = Fleet.stop_cloud(fleet, :oci)

    log =
      capture_log([level: :warning], fn ->
        assert {:ok, _, _, acked} =
                 MdsStore.put_acked(WireHttpBackend, bs, "logged", :crypto.strong_rand_bytes(256), k: 2, quorum: 3)

        assert length(acked) == 3
      end)

    assert log =~ "shard writes failed"
    assert log =~ "oci:"
    _ = {fleet, @clouds}
  end
end
