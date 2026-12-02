defmodule Smalt.Raid.MdsGuardTest do
  use ExUnit.Case, async: true

  alias Smalt.Raid.{MdsCodec, MdsStore}

  # Hand-written real backend over the in-memory backend with switchable faults.
  defmodule FaultBackend do
    @behaviour Smalt.Raid.L14StripeBackend

    alias Smalt.Raid.L14MemoryBackend, as: Mem

    @impl true
    def init(opts) do
      # Mem.init refuses under SMALT_RAID_BACKEND=wire_http_4cloud; the fault wrapper
      # must not depend on that env, so fall back to the memory backend's empty state.
      inner =
        case Mem.init([]) do
          {:ok, s} -> s
          {:error, _} -> %{meta: %{}, shards: %{}}
        end

      {:ok, %{inner: inner, faults: Keyword.get(opts, :faults, [])}}
    end

    @impl true
    def put_shard(%{faults: f, inner: i} = st, key, cloud, bin) do
      if :put_shard in f do
        {:error, :shard_down}
      else
        with {:ok, i2} <- Mem.put_shard(i, key, cloud, bin), do: {:ok, %{st | inner: i2}}
      end
    end

    @impl true
    def get_shard(st, key, cloud), do: Mem.get_shard(st.inner, key, cloud)

    @impl true
    def put_meta(%{faults: f, inner: i} = st, key, meta) do
      if :put_meta in f do
        {:error, :disk_full}
      else
        with {:ok, i2} <- Mem.put_meta(i, key, meta), do: {:ok, %{st | inner: i2}}
      end
    end

    @impl true
    def get_meta(st, key), do: Mem.get_meta(st.inner, key)

    @impl true
    def delete_key(%{faults: f, inner: i} = st, key) do
      if :delete_key in f do
        {:error, :delete_denied}
      else
        with {:ok, i2} <- Mem.delete_key(i, key), do: {:ok, %{st | inner: i2}}
      end
    end

    @impl true
    def list_keys(st), do: Mem.list_keys(st.inner)
  end

  test "decode refuses a stripe missing shard_hashes or shard_size" do
    {:ok, stripe} = MdsCodec.encode("guard payload", 2)
    assert {:ok, "guard payload"} = MdsCodec.decode(stripe)
    assert {:error, :invalid_stripe} = MdsCodec.decode(Map.delete(stripe, :shard_hashes))
    assert {:error, :invalid_stripe} = MdsCodec.decode(Map.delete(stripe, :shard_size))
    assert {:error, :invalid_stripe} = MdsCodec.decode(%{stripe | shard_hashes: nil})
  end

  test "quorum above the 4 clouds is refused at validation" do
    {:ok, bs} = FaultBackend.init([])

    assert {:error, {:invalid_quorum, 0xE50A}} =
             MdsStore.put(FaultBackend, bs, "q5", "data", k: 2, quorum: 5)

    assert :error = FaultBackend.get_meta(bs, "q5")
  end

  test "decode refuses negative or non-integer shard_size" do
    {:ok, stripe} = MdsCodec.encode("guard payload", 2)
    assert {:error, :invalid_stripe} = MdsCodec.decode(%{stripe | shard_size: -1})
    assert {:error, :invalid_stripe} = MdsCodec.decode(%{stripe | shard_size: 1.5})
    assert {:error, :invalid_stripe} = MdsCodec.decode(%{stripe | shard_size: "7"})
  end

  test "decode refuses shard_hashes with non-integer keys or non-binary values" do
    {:ok, stripe} = MdsCodec.encode("guard payload", 2)
    assert {:error, :invalid_stripe} = MdsCodec.decode(%{stripe | shard_hashes: Map.put(stripe.shard_hashes, "x", <<0>>)})
    assert {:error, :invalid_stripe} = MdsCodec.decode(%{stripe | shard_hashes: Map.put(stripe.shard_hashes, 9, :nope)})
    assert {:error, :invalid_stripe} = MdsCodec.decode(%{stripe | shard_hashes: Map.put(stripe.shard_hashes, 0, 123)})
  end

  test "non-integer or out-of-range k yields :invalid_k, not :invalid_quorum" do
    {:ok, bs} = FaultBackend.init([])

    for bad <- ["2", 2.0, nil, :two, 1, 4] do
      assert {:error, :invalid_k} = MdsStore.put(FaultBackend, bs, "k", "data", k: bad)
      assert {:error, :invalid_k} = MdsStore.put_acked(FaultBackend, bs, "k", "data", k: bad, quorum: 3)
    end

    # A valid k with a bad quorum still reports the quorum error.
    assert {:error, {:invalid_quorum, 0xE50A}} = MdsStore.put(FaultBackend, bs, "k", "data", k: 3, quorum: 2)
  end

  test "put_meta failure after quorum rolls back the shards (delete attempted)" do
    {:ok, bs} = FaultBackend.init(faults: [:put_meta])

    # Clean rollback: original meta error surfaced.
    assert {:error, :disk_full} = MdsStore.put(FaultBackend, bs, "o", "data", k: 2, quorum: 3)

    # Rollback attempted and failed: typed orphan error naming both reasons.
    {:ok, bs2} = FaultBackend.init(faults: [:put_meta, :delete_key])

    assert {:error, {:orphaned_shards, :disk_full, {:rollback_failed, :delete_denied}}} =
             MdsStore.put(FaultBackend, bs2, "o", "data", k: 2, quorum: 3)
  end

  test "put_meta failure on a pre-existing key does not delete the prior stripe" do
    {:ok, bs} = FaultBackend.init([])
    {:ok, bs, _} = MdsStore.put(FaultBackend, bs, "e", "first", k: 2, quorum: 3)

    # delete_key would fail loudly if (wrongly) attempted.
    faulty = %{bs | faults: [:put_meta, :delete_key]}
    assert {:error, :disk_full} = MdsStore.put(FaultBackend, faulty, "e", "second", k: 2, quorum: 3)
    assert {:ok, "first"} = MdsStore.get(FaultBackend, bs, "e")
  end

  test "scrub surfaces a failed meta refresh" do
    {:ok, bs} = FaultBackend.init([])
    {:ok, bs, _} = MdsStore.put(FaultBackend, bs, "m", "scrub me please", k: 2, quorum: 4)

    # Silently corrupt shard 0 (aws) so scrub has something to heal.
    {:ok, inner} = Smalt.Raid.L14MemoryBackend.put_shard(bs.inner, "m", :aws, "garbage")
    bs = %{bs | inner: inner}

    assert {:error, {:meta_refresh_failed, :disk_full}} =
             MdsStore.scrub(FaultBackend, %{bs | faults: [:put_meta]}, "m")
  end

  test "rollback failure on a refused write is surfaced in the error" do
    {:ok, bs} = FaultBackend.init(faults: [:put_shard, :delete_key])

    assert {:error, {:partition_refused, 0xE50A, {:rollback_failed, :delete_denied}}} =
             MdsStore.put(FaultBackend, bs, "r", "data", k: 2, quorum: 3)

    {:ok, bs2} = FaultBackend.init(faults: [:put_shard])

    assert {:error, {:partition_refused, 0xE50A}} =
             MdsStore.put(FaultBackend, bs2, "r", "data", k: 2, quorum: 3)
  end
end
