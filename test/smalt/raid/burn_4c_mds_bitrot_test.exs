Code.require_file("raid_wire_server.exs", __DIR__)

defmodule Smalt.Raid.Burn4cMdsBitrotTest do
  use ExUnit.Case, async: false

  alias Smalt.Raid.{MdsCodec, MdsStore, WireHttpBackend}
  alias Smalt.Raid.Test.{Fleet, WireServer}

  @moduletag timeout: 3_600_000

  @clouds [:aws, :azure, :gcp, :oci]

  defp subsets(_list, 0), do: [[]]
  defp subsets([], _), do: []
  defp subsets([h | t], n), do: for(s <- subsets(t, n - 1), do: [h | s]) ++ subsets(t, n)

  defp payload(i) do
    size = 100 + rem(i * 37, 400)
    seed = :crypto.hash(:sha256, <<i::64>>)
    binary_part(:binary.copy(seed, div(size, 32) + 1), 0, size)
  end

  # every third stripe is (3,4) and only used for single-cloud scenarios.
  defp k_for(i), do: if(rem(i, 3) == 2, do: 3, else: 2)

  describe "codec (pure)" do
    test "any k of 4 shards reconstruct bit-identically for k=2 and k=3" do
      sizes = [0, 1, 2, 3, 4, 5, 31, 32, 33, 255, 256, 1_000, 4_097]

      for k <- [2, 3], size <- sizes do
        payload = :crypto.strong_rand_bytes(size)
        {:ok, stripe} = MdsCodec.encode(payload, k)
        assert stripe.k == k and stripe.m == 4 - k and map_size(stripe.shards) == 4
        assert {:ok, :healthy} = MdsCodec.verify(stripe)

        for keep <- subsets([0, 1, 2, 3], k) do
          degraded = %{stripe | shards: Map.take(stripe.shards, keep)}
          assert {:ok, ^payload} = MdsCodec.decode(degraded), "k=#{k} size=#{size} keep=#{inspect(keep)}"
        end

        for keep <- subsets([0, 1, 2, 3], k - 1) do
          degraded = %{stripe | shards: Map.take(stripe.shards, keep)}
          assert {:error, :insufficient_shards} = MdsCodec.decode(degraded)
        end
      end
    end

    test "systematic: data shards are the payload chunks" do
      payload = :crypto.strong_rand_bytes(300)
      {:ok, s} = MdsCodec.encode(payload, 3)
      assert s.shards[0] <> s.shards[1] <> s.shards[2] == payload
    end

    test "invalid k and payload are typed errors" do
      assert {:error, :invalid_k} = MdsCodec.encode("x", 4)
      assert {:error, :invalid_payload} = MdsCodec.encode(:nope, 2)
    end

    test "every single-bit flip in every shard is detected as 0xE503 and healed by scrub" do
      payload = :crypto.strong_rand_bytes(97)

      for k <- [2, 3] do
        {:ok, stripe} = MdsCodec.encode(payload, k)

        for idx <- 0..3, bit <- 0..(stripe.shard_size * 8 - 1) do
          <<pre::bitstring-size(^bit), b::1, post::bitstring>> = stripe.shards[idx]
          rotten = <<pre::bitstring, 1 - b::1, post::bitstring>>
          bad = %{stripe | shards: Map.put(stripe.shards, idx, rotten)}

          assert {:error, {:shard_corrupt, 0xE503, [^idx]}} = MdsCodec.verify(bad)
          assert {:ok, ^payload} = MdsCodec.decode(bad)
          assert {:ok, healed, [^idx]} = MdsCodec.scrub(bad)
          assert healed.shards == stripe.shards
          assert {:ok, :healthy} = MdsCodec.verify(healed)
        end
      end
    end

    test "corruption beyond redundancy fails closed" do
      {:ok, stripe} = MdsCodec.encode(:crypto.strong_rand_bytes(64), 3)
      flip = fn bin -> <<b, rest::binary>> = bin; <<Bitwise.bxor(b, 1), rest::binary>> end
      shards = stripe.shards |> Map.update!(0, flip) |> Map.update!(1, flip)
      assert {:error, :insufficient_shards} = MdsCodec.scrub(%{stripe | shards: shards})
    end
  end

  describe "over real wire servers" do
    setup do
      root = Fleet.tmp_root("mds")
      fleet = Fleet.start(root)
      {:ok, bs} = WireHttpBackend.init(endpoints: fleet.endpoints)

      holder = %{fleet: fleet}
      on_exit(fn -> Fleet.stop_all(holder.fleet); File.rm_rf(root) end)
      %{fleet: fleet, bs: bs}
    end

    test "all 4 single and all 6 dual cloud blackouts reconstruct bit-identically; 1-bit rot healed",
         %{fleet: fleet, bs: bs} do
      n = System.get_env("OMNIBUS_RAID_STRIPES", "1000") |> String.to_integer()
      assert n >= 1_000 or System.get_env("OMNIBUS_RAID_STRIPES") != nil

      be = WireHttpBackend

      0..(n - 1)
      |> Task.async_stream(
        fn i ->
          {:ok, _, _} = MdsStore.put(be, bs, "stripe-#{i}", payload(i), k: k_for(i), quorum: 4, check_existing: false)
        end,
        max_concurrency: 16,
        timeout: 60_000
      )
      |> Enum.each(fn {:ok, _} -> :ok end)

      singles = for c <- @clouds, do: [c]
      duals = subsets(@clouds, 2)

      fleet =
        Enum.reduce(singles ++ duals, fleet, fn down, fleet ->
          fleet = Enum.reduce(down, fleet, &Fleet.stop_cloud(&2, &1))
          dual? = length(down) == 2

          indices = if dual?, do: Enum.filter(0..(n - 1), &(k_for(&1) == 2)), else: Enum.to_list(0..(n - 1))

          results =
            indices
            |> Task.async_stream(
              fn i -> {i, MdsStore.get(be, bs, "stripe-#{i}")} end,
              max_concurrency: 16,
              timeout: 60_000
            )
            |> Enum.flat_map(fn {:ok, {i, r}} -> if r == {:ok, payload(i)}, do: [], else: [{i, r}] end)

          assert results == [], "blackout #{inspect(down)}: #{length(results)} stripes mismatched, first: #{inspect(Enum.take(results, 1))}"

          Enum.reduce(down, fleet, &Fleet.start_cloud(&2, &1))
        end)

      # Silent 1-bit rot on a stored shard: detected (0xE503), tolerated by get, healed by scrub.
      for i <- Enum.take(0..(n - 1), 20), cloud <- @clouds do
        key = "stripe-#{i}"
        before = MdsStore.digest(be, bs, key)
        srv = fleet.servers[cloud]
        file = WireServer.file_for(srv, WireHttpBackend.object_path("smalt-raid", key, "#{cloud}.shard"))
        orig = File.read!(file)
        <<b, rest::binary>> = orig
        File.write!(file, <<Bitwise.bxor(b, 0x04), rest::binary>>)

        idx = Enum.find_index(@clouds, &(&1 == cloud))
        assert {:error, {:shard_corrupt, 0xE503, [^idx]}} = MdsStore.verify(be, bs, key)
        assert {:ok, payload(i)} == MdsStore.get(be, bs, key)
        assert {:ok, _, [^idx]} = MdsStore.scrub(be, bs, key)
        assert {:ok, :healthy} = MdsStore.verify(be, bs, key)
        assert File.read!(file) == orig
        assert MdsStore.digest(be, bs, key) == before
      end
    end
  end
end
