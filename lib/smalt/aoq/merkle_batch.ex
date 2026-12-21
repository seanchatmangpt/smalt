defmodule Smalt.Aoq.MerkleBatch do
  @moduledoc """
  Pure `:crypto.hash(:sha512, ...)` binary Merkle tree batcher for AoQ batches.

  Supports fixed power-of-two batch sizes:
  - `B = 128`   (depth 7,  proof sibling bytes = `7 * 64 = 448 B`)
  - `B = 1_024` (depth 10, proof sibling bytes = `10 * 64 = 640 B`)

  Uses domain-separated SHA-512 hashing:
  - Leaf:     `SHA-512(<<0x00, leaf::binary>>)`
  - Internal: `SHA-512(<<0x01, left::binary-size(64), right::binary-size(64)>>)`
  """

  import Bitwise, only: [band: 2, bsr: 2]

  @digest_bytes 64
  @leaf_prefix <<0x00>>
  @node_prefix <<0x01>>
  @supported_sizes [128, 1_024]

  @type digest :: <<_::512>>
  @type proof :: {non_neg_integer(), binary()}
  @type error_reason :: :unsupported_batch_size | :invalid_leaves | :index_out_of_range

  @spec digest_bytes() :: 64
  def digest_bytes, do: @digest_bytes

  @spec supported_batch_sizes() :: [pos_integer()]
  def supported_batch_sizes, do: @supported_sizes

  @spec depth_for(pos_integer()) :: {:ok, 7 | 10} | {:error, :unsupported_batch_size}
  def depth_for(128), do: {:ok, 7}
  def depth_for(1_024), do: {:ok, 10}
  def depth_for(_), do: {:error, :unsupported_batch_size}

  @spec proof_bytes_for(pos_integer()) :: {:ok, 448 | 640} | {:error, :unsupported_batch_size}
  def proof_bytes_for(128), do: {:ok, 448}
  def proof_bytes_for(1_024), do: {:ok, 640}
  def proof_bytes_for(_), do: {:error, :unsupported_batch_size}

  @spec leaf_hash(binary()) :: digest()
  def leaf_hash(leaf) when is_binary(leaf) do
    :crypto.hash(:sha512, [@leaf_prefix, leaf])
  end

  @spec node_hash(digest(), digest()) :: digest()
  def node_hash(<<_::binary-size(@digest_bytes)>> = left, <<_::binary-size(@digest_bytes)>> = right) do
    :crypto.hash(:sha512, [@node_prefix, left, right])
  end

  @doc """
  Computes the SHA-512 Merkle root for a batch of 128 or 1,024 binary leaves.
  """
  @spec root([binary()]) :: {:ok, digest()} | {:error, error_reason()}
  def root(leaves) when is_list(leaves) do
    with {:ok, _depth} <- validate_leaves(leaves) do
      hashed = Enum.map(leaves, &leaf_hash/1)
      [merkle_root] = reduce_to_root(hashed)
      {:ok, merkle_root}
    end
  end

  def root(_), do: {:error, :invalid_leaves}

  @doc """
  Builds an inclusion proof `{index, siblings_bin}` for the leaf at `index`.

  `siblings_bin` is the concatenation of sibling SHA-512 digests from leaf level
  up to the root (`448` bytes for `B = 128`, `640` bytes for `B = 1_024`).
  """
  @spec proof([binary()], non_neg_integer()) :: {:ok, proof()} | {:error, error_reason()}
  def proof(leaves, index) when is_list(leaves) and is_integer(index) and index >= 0 do
    len = length(leaves)

    with {:ok, _depth} <- validate_leaves_with_len(leaves, len),
         true <- index < len || {:error, :index_out_of_range} do
      hashed = Enum.map(leaves, &leaf_hash/1)
      siblings = collect_siblings(hashed, index, [])
      {:ok, {index, IO.iodata_to_binary(siblings)}}
    end
  end

  def proof(leaves, _index) when is_list(leaves), do: {:error, :index_out_of_range}
  def proof(_, _), do: {:error, :invalid_leaves}

  @doc """
  Verifies an inclusion proof `{index, siblings_bin}` for `leaf` against `expected_root`.

  Returns `false` on any malformed root, leaf, index, proof length, or digest mismatch.
  """
  @spec verify(digest(), binary(), proof()) :: boolean()
  def verify(
        <<_::binary-size(@digest_bytes)>> = expected_root,
        leaf,
        {index, siblings_bin}
      )
      when is_binary(leaf) and is_integer(index) and index >= 0 and is_binary(siblings_bin) do
    proof_len = byte_size(siblings_bin)

    cond do
      proof_len == 448 and index < 128 ->
        computed = fold_proof(leaf_hash(leaf), index, siblings_bin)
        :crypto.hash_equals(computed, expected_root)

      proof_len == 640 and index < 1_024 ->
        computed = fold_proof(leaf_hash(leaf), index, siblings_bin)
        :crypto.hash_equals(computed, expected_root)

      true ->
        false
    end
  end

  def verify(_, _, _), do: false

  defp validate_leaves(leaves) do
    validate_leaves_with_len(leaves, length(leaves))
  end

  defp validate_leaves_with_len(leaves, len) do
    with {:ok, depth} <- depth_for(len) do
      if Enum.all?(leaves, &is_binary/1) do
        {:ok, depth}
      else
        {:error, :invalid_leaves}
      end
    end
  end

  defp reduce_to_root([_root] = level), do: level

  defp reduce_to_root(level) do
    level
    |> pair_hash()
    |> reduce_to_root()
  end

  defp pair_hash([]), do: []

  defp pair_hash([left, right | rest]) do
    [node_hash(left, right) | pair_hash(rest)]
  end

  defp collect_siblings([_root], _index, acc), do: Enum.reverse(acc)

  defp collect_siblings(level, index, acc) do
    sibling_index = Bitwise.bxor(index, 1)
    sibling = Enum.at(level, sibling_index)
    next_level = pair_hash(level)
    collect_siblings(next_level, bsr(index, 1), [sibling | acc])
  end

  defp fold_proof(current, _index, <<>>), do: current

  defp fold_proof(current, index, <<sibling::binary-size(@digest_bytes), rest::binary>>) do
    next_hash =
      if band(index, 1) == 0 do
        node_hash(current, sibling)
      else
        node_hash(sibling, current)
      end

    fold_proof(next_hash, bsr(index, 1), rest)
  end
end
