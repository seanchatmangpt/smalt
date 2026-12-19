defmodule Smalt.Raid.MdsGfTest do
  use ExUnit.Case, async: true

  import Bitwise

  alias Smalt.Raid.MdsCodec

  @payload for i <- 0..999, into: <<>>, do: <<rem(i * 31 + div(i, 7) + 5, 256)>>

  defp subsets(2), do: for(a <- 0..3, b <- (a + 1)..3//1, do: [a, b])

  defp subsets(3), do: for(a <- 0..3, b <- (a + 1)..3//1, c <- (b + 1)..3//1, do: [a, b, c])

  defp restrict(stripe, idxs), do: %{stripe | shards: Map.take(stripe.shards, idxs)}

  describe "GF(256) 0x11D arithmetic" do
    test "known vectors" do
      assert MdsCodec.gf_mul(2, 128) == 0x1D
      assert MdsCodec.gf_mul(3, 7) == 9
      assert MdsCodec.gf_mul(0, 77) == 0
      assert MdsCodec.gf_mul(1, 200) == 200
    end

    test "a * inv(a) == 1 for all 1..255" do
      for a <- 1..255 do
        assert MdsCodec.gf_mul(a, MdsCodec.gf_inv(a)) == 1
      end
    end

    test "multiplication is commutative and distributes over xor (sampled grid)" do
      for a <- 0..255//7, b <- 0..255//11, c <- 0..255//13 do
        assert MdsCodec.gf_mul(a, b) == MdsCodec.gf_mul(b, a)

        assert MdsCodec.gf_mul(a, bxor(b, c)) ==
                 bxor(MdsCodec.gf_mul(a, b), MdsCodec.gf_mul(a, c))
      end
    end
  end

  describe "encode/decode" do
    test "invalid k is refused" do
      assert {:error, :invalid_k} = MdsCodec.encode(@payload, 4)
      assert {:error, :invalid_k} = MdsCodec.encode(@payload, 1)
    end

    for k <- [2, 3] do
      test "empty payload round-trips for k=#{k}" do
        {:ok, stripe} = MdsCodec.encode(<<>>, unquote(k))
        assert {:ok, <<>>} = MdsCodec.decode(stripe)

        for idxs <- subsets(unquote(k)) do
          assert {:ok, <<>>} = MdsCodec.decode(restrict(stripe, idxs))
        end
      end

      test "every #{k}-subset of shards decodes to the original (k=#{k}, n=4)" do
        {:ok, stripe} = MdsCodec.encode(@payload, unquote(k))
        assert map_size(stripe.shards) == 4

        for idxs <- subsets(unquote(k)) do
          assert {:ok, @payload} == MdsCodec.decode(restrict(stripe, idxs)),
                 "subset #{inspect(idxs)} failed"
        end
      end

      test "fewer than k shards is refused for k=#{k}" do
        {:ok, stripe} = MdsCodec.encode(@payload, unquote(k))

        assert {:error, :insufficient_shards} =
                 MdsCodec.decode(restrict(stripe, Enum.to_list(0..(unquote(k) - 2))))
      end
    end
  end

  describe "forged parity" do
    test "bit-flipped shard 3 with stale hash is ignored, never garbage (k=2, shards 2,3)" do
      {:ok, stripe} = MdsCodec.encode(@payload, 2)
      <<first, rest::binary>> = stripe.shards[3]
      forged = %{stripe | shards: %{2 => stripe.shards[2], 3 => <<bxor(first, 1), rest::binary>>}}

      assert MdsCodec.corrupt_indices(forged) == [3]
      assert {:error, :insufficient_shards} = MdsCodec.decode(forged)
    end

    test "forged shard 3 with a recomputed hash is refused with :checksum_mismatch" do
      {:ok, stripe} = MdsCodec.encode(@payload, 2)
      <<first, rest::binary>> = stripe.shards[3]
      bad = <<bxor(first, 1), rest::binary>>

      forged = %{
        stripe
        | shards: %{2 => stripe.shards[2], 3 => bad},
          shard_hashes: Map.put(stripe.shard_hashes, 3, :crypto.hash(:sha256, bad))
      }

      assert {:error, :checksum_mismatch} = MdsCodec.decode(forged)
    end
  end
end

defmodule Smalt.Raid.MdsCodecTest do
  use ExUnit.Case, async: true

  alias Smalt.Raid.MdsCodec

  setup do
    payload = :crypto.strong_rand_bytes(101)
    %{payload: payload}
  end

  for k <- [2, 3] do
    test "decode with original_size beyond k*shard_size returns :invalid_stripe (k=#{k})",
         %{payload: payload} do
      {:ok, stripe} = MdsCodec.encode(payload, unquote(k))
      bad = %{stripe | original_size: stripe.k * stripe.shard_size + 1}
      assert {:error, :invalid_stripe} = MdsCodec.decode(bad)
      assert {:error, :invalid_stripe} = MdsCodec.scrub(bad)
    end

    test "decode with negative original_size returns :invalid_stripe (k=#{k})",
         %{payload: payload} do
      {:ok, stripe} = MdsCodec.encode(payload, unquote(k))
      assert {:error, :invalid_stripe} = MdsCodec.decode(%{stripe | original_size: -1})
    end

    test "decode with original_size exactly k*shard_size and wrong checksum is :checksum_mismatch (k=#{k})",
         %{payload: payload} do
      {:ok, stripe} = MdsCodec.encode(payload, unquote(k))
      edge = %{stripe | original_size: stripe.k * stripe.shard_size}
      assert {:error, :checksum_mismatch} = MdsCodec.decode(edge)
    end

    test "scrub with incomplete shard_hashes is :incomplete_shard_hashes, not :checksum_mismatch (k=#{k})",
         %{payload: payload} do
      {:ok, stripe} = MdsCodec.encode(payload, unquote(k))
      # Drop the hash of a parity shard: decode still succeeds from the k clean data shards.
      partial = %{stripe | shard_hashes: Map.delete(stripe.shard_hashes, 3)}
      assert {:ok, ^payload} = MdsCodec.decode(partial)
      assert {:error, :incomplete_shard_hashes} = MdsCodec.scrub(partial)

      empty = %{stripe | shard_hashes: %{}}
      assert {:error, reason} = MdsCodec.scrub(empty)
      assert reason in [:insufficient_shards, :incomplete_shard_hashes]
    end

    test "scrub with complete but wrong hashes stays :checksum_mismatch (k=#{k})",
         %{payload: payload} do
      {:ok, stripe} = MdsCodec.encode(payload, unquote(k))
      # Hash of shard 3 replaced and its shard replaced to match: shard is "valid" but wrong.
      forged = <<0>> |> :binary.copy(stripe.shard_size)
      hashes = Map.put(stripe.shard_hashes, 3, :crypto.hash(:sha256, forged))
      shards = Map.put(stripe.shards, 3, forged)
      tampered = %{stripe | shard_hashes: hashes, shards: shards}
      assert {:error, :checksum_mismatch} = MdsCodec.scrub(tampered)
    end
  end
end
