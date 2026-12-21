defmodule Smalt.Aoq.MerkleBatchTest do
  use ExUnit.Case, async: true

  alias Smalt.Aoq.MerkleBatch

  defp flip_bit(bin, byte_offset, bit_mask) do
    <<prefix::binary-size(byte_offset), b, suffix::binary>> = bin
    <<prefix::binary, Bitwise.bxor(b, bit_mask), suffix::binary>>
  end

  defp make_leaves(count) do
    for i <- 0..(count - 1), do: <<"aoq-leaf-", i::big-unsigned-integer-size(32)>>
  end

  test "exposes SHA-512 constants and fixed batch-size geometry" do
    assert MerkleBatch.digest_bytes() == 64
    assert MerkleBatch.supported_batch_sizes() == [128, 1_024]
    assert MerkleBatch.depth_for(128) == {:ok, 7}
    assert MerkleBatch.depth_for(1_024) == {:ok, 10}
    assert MerkleBatch.depth_for(64) == {:error, :unsupported_batch_size}
    assert MerkleBatch.proof_bytes_for(128) == {:ok, 448}
    assert MerkleBatch.proof_bytes_for(1_024) == {:ok, 640}
    assert MerkleBatch.proof_bytes_for(256) == {:error, :unsupported_batch_size}
  end

  test "B=128 produces 64 B root, 448 B proof, and verifies positive inclusions" do
    leaves = make_leaves(128)
    assert {:ok, root} = MerkleBatch.root(leaves)
    assert byte_size(root) == 64

    for idx <- [0, 63, 127] do
      assert {:ok, {^idx, siblings}} = MerkleBatch.proof(leaves, idx)
      assert byte_size(siblings) == 448
      assert MerkleBatch.verify(root, Enum.at(leaves, idx), {idx, siblings})
    end
  end

  test "B=1024 produces 64 B root, 640 B proof, and verifies positive inclusions" do
    leaves = make_leaves(1_024)
    assert {:ok, root} = MerkleBatch.root(leaves)
    assert byte_size(root) == 64

    for idx <- [0, 511, 1_023] do
      assert {:ok, {^idx, siblings}} = MerkleBatch.proof(leaves, idx)
      assert byte_size(siblings) == 640
      assert MerkleBatch.verify(root, Enum.at(leaves, idx), {idx, siblings})
    end
  end

  test "red witness: 1-bit tamper in leaf, proof, or root fails verification" do
    leaves = make_leaves(128)
    {:ok, root} = MerkleBatch.root(leaves)
    idx = 42
    leaf = Enum.at(leaves, idx)
    {:ok, {^idx, siblings}} = MerkleBatch.proof(leaves, idx)

    assert MerkleBatch.verify(root, leaf, {idx, siblings})

    tampered_leaf = flip_bit(leaf, byte_size(leaf) - 1, 0x01)
    refute MerkleBatch.verify(root, tampered_leaf, {idx, siblings})

    tampered_siblings = flip_bit(siblings, 0, 0x01)
    refute MerkleBatch.verify(root, leaf, {idx, tampered_siblings})

    tampered_last_sibling = flip_bit(siblings, byte_size(siblings) - 1, 0x01)
    refute MerkleBatch.verify(root, leaf, {idx, tampered_last_sibling})

    tampered_root = flip_bit(root, 0, 0x01)
    refute MerkleBatch.verify(tampered_root, leaf, {idx, siblings})

    refute MerkleBatch.verify(root, leaf, {idx + 1, siblings})
  end

  test "rejects unsupported batch sizes, out-of-range indices, and malformed inputs" do
    assert {:error, :unsupported_batch_size} = MerkleBatch.root(make_leaves(64))
    assert {:error, :unsupported_batch_size} = MerkleBatch.proof(make_leaves(256), 0)
    assert {:error, :index_out_of_range} = MerkleBatch.proof(make_leaves(128), 128)
    assert {:error, :index_out_of_range} = MerkleBatch.proof(make_leaves(128), -1)
    assert {:error, :invalid_leaves} = MerkleBatch.root(:not_a_list)

    leaves = make_leaves(128)
    {:ok, root} = MerkleBatch.root(leaves)
    {:ok, {0, siblings}} = MerkleBatch.proof(leaves, 0)

    refute MerkleBatch.verify(binary_part(root, 0, 32), Enum.at(leaves, 0), {0, siblings})
    refute MerkleBatch.verify(root, Enum.at(leaves, 0), {0, binary_part(siblings, 0, 384)})
  end
end
