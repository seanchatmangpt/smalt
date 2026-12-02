defmodule Smalt.Raid.SovereignRaidTest do
  use ExUnit.Case, async: true

  alias Smalt.Raid.SovereignRaid

  # Per-test private root + supervised store: no dependence on the global :raid_root env or cwd.
  defp start_store! do
    root = Path.join(System.tmp_dir!(), "sr_store_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf(root) end)
    start_supervised!({SovereignRaid, root: root})
  end

  describe "encode/1 and decode/1" do
    test "encodes into 4 cloud shards (AWS, Azure, GCP, OCI) and decodes losslessly" do
      payload = "sovereign-multi-cloud-payload-0123456789abcdef"
      assert {:ok, stripe} = SovereignRaid.encode(payload)
      assert stripe.k == 3
      assert stripe.m == 1
      assert stripe.original_size == byte_size(payload)
      assert Map.keys(stripe.shards) |> Enum.sort() == [:aws, :azure, :gcp, :oci]
      assert {:ok, ^payload} = SovereignRaid.decode(stripe)
    end

    test "reconstructs 100% losslessly under any single cloud outage" do
      payloads = [
        <<>>,
        <<"x">>,
        <<"ab">>,
        <<"abc">>,
        <<"abcd">>,
        :crypto.strong_rand_bytes(1024),
        :crypto.strong_rand_bytes(1025),
        :crypto.strong_rand_bytes(1026)
      ]

      for payload <- payloads do
        {:ok, stripe} = SovereignRaid.encode(payload)

        for cloud <- SovereignRaid.clouds() do
          degraded = SovereignRaid.simulate_outage(stripe, cloud)
          refute Map.has_key?(degraded.shards, cloud)

          assert {:ok, ^payload} = SovereignRaid.decode(degraded),
                 "failed to reconstruct payload of size #{byte_size(payload)} when #{cloud} was offline"
        end
      end
    end

    test "returns insufficient_shards when 2 or more clouds are down" do
      {:ok, stripe} = SovereignRaid.encode("critical-board-data")
      degraded = SovereignRaid.simulate_outage(stripe, [:aws, :gcp])
      assert {:error, :insufficient_shards} = SovereignRaid.decode(degraded)
    end

    test "detects shard corruption via checksum mismatch when degraded or multiple shards corrupt" do
      {:ok, stripe} = SovereignRaid.encode("integrity-checked-payload")
      <<first, rest::binary>> = stripe.shards.aws
      one_corrupt = put_in(stripe, [:shards, :aws], <<Bitwise.bxor(first, 0xFF), rest::binary>>)

      # With all 4 shards present, 1 corrupt shard is recovered from the remaining 3.
      assert {:ok, "integrity-checked-payload"} = SovereignRaid.decode(one_corrupt)

      # With a 3-shard degraded stripe, any single corrupt shard cannot be masked and fails closed.
      degraded_corrupt = SovereignRaid.simulate_outage(one_corrupt, :oci)
      assert {:error, :checksum_mismatch} = SovereignRaid.decode(degraded_corrupt)
    end

    test "fails closed with checksum_mismatch on wrong-length checksum without raising" do
      {:ok, stripe} = SovereignRaid.encode("length-checked-payload")
      bad_checksum = %{stripe | checksum: <<"short">>}
      assert {:error, :checksum_mismatch} = SovereignRaid.decode(bad_checksum)
    end

    test "refuses decode and fails closed when any 2 of 4 shards are corrupted" do
      payload = "sovereign-fault-injection-payload-" <> :crypto.strong_rand_bytes(256)
      {:ok, stripe} = SovereignRaid.encode(payload)
      clouds = SovereignRaid.clouds()

      pairs =
        for c1 <- clouds, c2 <- clouds, c1 < c2 do
          {c1, c2}
        end

      assert length(pairs) == 6

      for {c1, c2} <- pairs do
        # Same-length bit-flip corruption on 2 of 4 shards must fail closed via checksum
        corrupted =
          Enum.reduce([c1, c2], stripe, fn cloud, acc ->
            <<first, rest::binary>> = acc.shards[cloud]
            put_in(acc, [:shards, cloud], <<Bitwise.bxor(first, 0xFF), rest::binary>>)
          end)

        assert {:error, :checksum_mismatch} = SovereignRaid.decode(corrupted),
               "expected checksum_mismatch when #{c1} and #{c2} shards are bit-flipped"

        # Truncated/garbage-length corruption on 2 of 4 shards must fail closed
        truncated =
          Enum.reduce([c1, c2], stripe, fn cloud, acc ->
            put_in(acc, [:shards, cloud], <<"corrupt">>)
          end)

        assert {:error, :insufficient_shards} = SovereignRaid.decode(truncated),
               "expected insufficient_shards when #{c1} and #{c2} shards are truncated"
      end
    end

    test "repairs any single missing cloud shard back to 4 healthy shards" do
      {:ok, stripe} = SovereignRaid.encode("repairable-stripe-content")

      for cloud <- SovereignRaid.clouds() do
        degraded = SovereignRaid.simulate_outage(stripe, cloud)
        assert {:ok, repaired} = SovereignRaid.repair(degraded)
        assert repaired.shards[cloud] == stripe.shards[cloud]
        assert {:ok, "repairable-stripe-content"} = SovereignRaid.decode(repaired)
      end
    end
  end

  describe "GenServer store" do
    test "put, get, delete, list and transparent single-cloud outage failover" do
      store = start_store!()
      assert {:ok, _stripe} = SovereignRaid.put(store, "k1", "alpha-data")
      assert {:ok, _stripe} = SovereignRaid.put(store, "k2", "beta-data")
      assert SovereignRaid.list(store) == ["k1", "k2"]

      assert :ok = SovereignRaid.set_offline_clouds(store, [:azure])
      assert {:ok, "alpha-data"} = SovereignRaid.get(store, "k1")

      assert :ok = SovereignRaid.set_offline_clouds(store, [:aws, :oci])
      assert {:error, :insufficient_shards} = SovereignRaid.get(store, "k1")

      assert :ok = SovereignRaid.delete(store, "k1")
      assert {:error, :not_found} = SovereignRaid.get(store, "k1")
    end
  end

  describe "4-Cloud RAID degraded-cloud failover (Azure outage -> AWS+GCP+OCI)" do
    test "deletes Azure shard and reconstructs payload and Azure shard from AWS+GCP+OCI" do
      payload =
        "statutory-compliance-record:sb923:eu-data-act-art29-34:eu-ai-act:" <>
          :crypto.strong_rand_bytes(4096)

      assert {:ok, stripe} = SovereignRaid.encode(payload)
      assert Map.keys(stripe.shards) |> Enum.sort() == [:aws, :azure, :gcp, :oci]
      original_azure_shard = Map.fetch!(stripe.shards, :azure)

      # Delete Azure shard, leaving only AWS + GCP + OCI
      degraded = %{stripe | shards: Map.delete(stripe.shards, :azure)}
      refute Map.has_key?(degraded.shards, :azure)
      assert Map.keys(degraded.shards) |> Enum.sort() == [:aws, :gcp, :oci]

      # Reconstruct original payload losslessly from AWS + GCP + OCI
      assert {:ok, ^payload} = SovereignRaid.decode(degraded)

      # Repair the missing Azure shard from AWS + GCP + OCI and verify byte-for-byte identity
      assert {:ok, repaired} = SovereignRaid.repair(degraded)
      assert Map.keys(repaired.shards) |> Enum.sort() == [:aws, :azure, :gcp, :oci]
      assert repaired.shards.azure == original_azure_shard
      assert {:ok, ^payload} = SovereignRaid.decode(repaired)
    end

    test "GenServer store fails over transparently to AWS+GCP+OCI when Azure is offline" do
      store = start_store!()
      payload = "eu-data-act-portability-payload-" <> :crypto.strong_rand_bytes(512)
      assert {:ok, _stripe} = SovereignRaid.put(store, "sovereign/audit/001", payload)

      # Per-call degraded read with Azure offline
      assert {:ok, ^payload} =
               SovereignRaid.get(store, "sovereign/audit/001", offline_clouds: [:azure])

      # Store-wide Azure outage failover
      assert :ok = SovereignRaid.set_offline_clouds(store, [:azure])
      assert {:ok, ^payload} = SovereignRaid.get(store, "sovereign/audit/001")
    end
  end

  describe "child_spec/1 and supervision" do
    test "keys child specs by :name, expanded :root, or __MODULE__ and supervises multiple instances" do
      base_tmp = Path.join(System.tmp_dir!(), "sr_sup_#{System.unique_integer([:positive])}")
      root1 = Path.join(base_tmp, "r1")
      root2 = Path.join(base_tmp, "r2")
      on_exit(fn -> File.rm_rf(base_tmp) end)

      assert %{id: SovereignRaid} = SovereignRaid.child_spec([])
      assert %{id: :custom_raid} = SovereignRaid.child_spec(name: :custom_raid)

      assert %{id: {SovereignRaid, expanded_root1}} = SovereignRaid.child_spec(root: root1)
      assert expanded_root1 == Path.expand(root1)

      name1 = :"sr_sup_a_#{System.unique_integer([:positive])}"
      name2 = :"sr_sup_b_#{System.unique_integer([:positive])}"

      {:ok, sup} =
        Supervisor.start_link(
          [
            {SovereignRaid, name: name1},
            {SovereignRaid, name: name2},
            {SovereignRaid, root: root1},
            {SovereignRaid, root: root2}
          ],
          strategy: :one_for_one
        )

      on_exit(fn -> if Process.alive?(sup), do: Supervisor.stop(sup) end)

      assert {:ok, _} = SovereignRaid.put(name1, "k", "v1")
      assert {:ok, _} = SovereignRaid.put(name2, "k", "v2")
      assert {:ok, "v1"} = SovereignRaid.get(name1, "k")
      assert {:ok, "v2"} = SovereignRaid.get(name2, "k")

      children = Supervisor.which_children(sup)
      assert length(children) == 4

      {_, root1_pid, :worker, _} =
        List.keyfind(children, {SovereignRaid, Path.expand(root1)}, 0)

      {_, root2_pid, :worker, _} =
        List.keyfind(children, {SovereignRaid, Path.expand(root2)}, 0)

      assert {:ok, _} = SovereignRaid.put(root1_pid, "only_r1", "payload-r1")
      assert {:ok, "payload-r1"} = SovereignRaid.get(root1_pid, "only_r1")
      assert {:error, :not_found} = SovereignRaid.get(root2_pid, "only_r1")
      Supervisor.stop(sup)
    end
  end

  describe "repair_key/2" do
    test "returns :not_found for missing key and keeps healthy stripe intact" do
      store = start_store!()
      assert {:error, :not_found} = SovereignRaid.repair_key(store, "missing")

      assert {:ok, put_stripe} = SovereignRaid.put(store, "healthy", "sovereign-healthy-payload")
      assert {:ok, repaired} = SovereignRaid.repair_key(store, "healthy")
      assert repaired.shards == put_stripe.shards
      assert {:ok, "sovereign-healthy-payload"} = SovereignRaid.get(store, "healthy")
    end
  end
end
