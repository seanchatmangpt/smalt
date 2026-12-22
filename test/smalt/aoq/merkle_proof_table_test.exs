defmodule Smalt.Aoq.MerkleProofTableTest do
  use ExUnit.Case, async: true

  alias Smalt.Aoq.MerkleBatch

  @digest_bytes 64

  # Canonical SHA-512 binary Merkle proof-size table: {batch_size, depth, proof_bytes}.
  @proof_table [
    {16, 4, 256},
    {64, 6, 384},
    {128, 7, 448},
    {256, 8, 512},
    {1_024, 10, 640}
  ]

  test "all 5 proof sizes satisfy 2^depth == batch_size and proof_bytes == depth * 64" do
    assert length(@proof_table) == 5
    assert MerkleBatch.digest_bytes() == @digest_bytes

    for {batch_size, depth, proof_bytes} <- @proof_table do
      assert Integer.pow(2, depth) == batch_size
      assert proof_bytes == depth * @digest_bytes
      assert rem(proof_bytes, @digest_bytes) == 0
      assert div(proof_bytes, @digest_bytes) == depth
    end
  end

  test "proof sizes are strictly increasing with batch size and depth" do
    sizes = Enum.map(@proof_table, fn {_b, _d, bytes} -> bytes end)
    assert sizes == Enum.sort(sizes)
    assert sizes == Enum.uniq(sizes)
  end

  test "MerkleBatch geometry matches the table for supported batch sizes" do
    for {batch_size, depth, proof_bytes} <- @proof_table,
        batch_size in MerkleBatch.supported_batch_sizes() do
      assert MerkleBatch.depth_for(batch_size) == {:ok, depth}
      assert MerkleBatch.proof_bytes_for(batch_size) == {:ok, proof_bytes}
      assert proof_bytes == depth * MerkleBatch.digest_bytes()
    end
  end

  test "red witness: unsupported table entries return :unsupported_batch_size from MerkleBatch" do
    for {batch_size, _depth, _proof_bytes} <- @proof_table,
        batch_size not in MerkleBatch.supported_batch_sizes() do
      assert MerkleBatch.depth_for(batch_size) == {:error, :unsupported_batch_size}
      assert MerkleBatch.proof_bytes_for(batch_size) == {:error, :unsupported_batch_size}
    end
  end
end
