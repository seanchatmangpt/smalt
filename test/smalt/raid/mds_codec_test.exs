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
