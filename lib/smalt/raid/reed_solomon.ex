defmodule Smalt.Raid.ReedSolomon do
  @moduledoc """
  General systematic Reed-Solomon (Cauchy) erasure code over GF(2^8), primitive
  polynomial 0x11D, for `k` data shards plus `m` parity shards (`n = k + m <= 255`).

  Any `k` of the `n` shards recover the data (MDS). Shards `0..k-1` are the data
  shards verbatim; shards `k..n-1` are parity. Parity row `r`, data column `j` has
  coefficient `1 / ((k + r) XOR j)`; the two index sets are disjoint so every
  coefficient is defined and every `k x k` submatrix of the generator is invertible.

  This generalises `Smalt.Raid.MdsCodec` (fixed `n = 4`, stripe metadata, hashes);
  it reuses that module's GF(256) `gf_mul/2` and `gf_inv/1`. All functions are
  pure; bad input returns `{:error, atom}`, never raises.

  Errors: `:invalid_k`, `:invalid_parity_count`, `:too_many_shards`,
  `:invalid_shard`, `:empty_shard`, `:shard_size_mismatch`,
  `:shard_count_mismatch`, `:insufficient_shards`, `:singular_matrix`.

  ## Examples

      iex> alias Smalt.Raid.ReedSolomon, as: RS
      iex> {:ok, [d0, d1, p0, p1]} = RS.encode(["abcd", "efgh"], 2)
      iex> {:ok, data} = RS.reconstruct([nil, nil, p0, p1], 2, 2)
      iex> data
      ["abcd", "efgh"]
      iex> d0 == "abcd" and d1 == "efgh"
      true

      iex> alias Smalt.Raid.ReedSolomon, as: RS
      iex> {:ok, [d0, d1, d2, p0]} = RS.encode(["aa", "bb", "cc"], 1)
      iex> RS.reconstruct([d0, nil, d2, p0], 3, 1)
      {:ok, ["aa", "bb", "cc"]}

      iex> Smalt.Raid.ReedSolomon.encode(["ab", "c"], 2)
      {:error, :shard_size_mismatch}

      iex> Smalt.Raid.ReedSolomon.reconstruct([nil, nil, "ab", nil], 2, 2)
      {:error, :insufficient_shards}

      iex> Smalt.Raid.ReedSolomon.encode([], 2)
      {:error, :invalid_k}
  """

  import Bitwise

  alias Smalt.Raid.MdsCodec

  @max_shards 255

  @type shard :: binary()

  @doc """
  Encodes `data_shards` (equal-size, non-empty binaries; `k = length`) with
  `parity_count` parity shards. Returns all `k + parity_count` shards, data first.
  """
  @spec encode([shard()], pos_integer()) :: {:ok, [shard()]} | {:error, atom()}
  def encode(data_shards, parity_count) when is_integer(parity_count) do
    with true <- proper_list?(data_shards) or {:error, :invalid_shard},
         k = length(data_shards),
         :ok <- check_dims(k, parity_count),
         {:ok, size} <- uniform_size(data_shards) do
      zero = :binary.copy(<<0>>, size)

      parity =
        for r <- 0..(parity_count - 1) do
          data_shards
          |> Enum.with_index()
          |> Enum.reduce(zero, fn {d, j}, acc -> xor_bin(acc, mul_bin(coeff(k, r, j), d)) end)
        end

      {:ok, data_shards ++ parity}
    end
  end

  def encode(_, _), do: {:error, :invalid_shard}

  @doc """
  Recovers the `k` data shards from a list of `k + m` entries where missing shards
  are `nil`. Needs at least `k` present, equal-size shards.
  """
  @spec reconstruct([shard() | nil], pos_integer(), pos_integer()) ::
          {:ok, [shard()]} | {:error, atom()}
  def reconstruct(shards, k, m) when is_integer(k) and is_integer(m) do
    with true <- proper_list?(shards) or {:error, :invalid_shard},
         :ok <- check_dims(k, m),
         :ok <- check_count(shards, k + m),
         present = for({s, i} <- Enum.with_index(shards), s != nil, do: {i, s}),
         {:ok, size} <- uniform_size(Enum.map(present, &elem(&1, 1))),
         :ok <- check_enough(present, k) do
      chosen = Enum.take(present, k)
      idxs = Enum.map(chosen, &elem(&1, 0))

      if idxs == Enum.to_list(0..(k - 1)) do
        {:ok, Enum.map(chosen, &elem(&1, 1))}
      else
        solve(k, chosen, size)
      end
    end
  end

  def reconstruct(_, _, _), do: {:error, :invalid_shard}

  # --- validation ---

  # Non-raising proper-list check (is_list/1 accepts improper lists; length/1 raises on them).
  defp proper_list?([]), do: true
  defp proper_list?([_ | t]), do: proper_list?(t)
  defp proper_list?(_), do: false

  defp check_dims(k, _m) when k < 1, do: {:error, :invalid_k}
  defp check_dims(_k, m) when m < 1, do: {:error, :invalid_parity_count}
  defp check_dims(k, m) when k + m > @max_shards, do: {:error, :too_many_shards}
  defp check_dims(_, _), do: :ok

  defp check_count(shards, n), do: if(length(shards) == n, do: :ok, else: {:error, :shard_count_mismatch})

  defp check_enough(present, k),
    do: if(length(present) >= k, do: :ok, else: {:error, :insufficient_shards})

  defp uniform_size([]), do: {:error, :insufficient_shards}

  defp uniform_size(shards) do
    cond do
      not Enum.all?(shards, &is_binary/1) -> {:error, :invalid_shard}
      Enum.any?(shards, &(byte_size(&1) == 0)) -> {:error, :empty_shard}
      true ->
        case shards |> Enum.map(&byte_size/1) |> Enum.uniq() do
          [size] -> {:ok, size}
          _ -> {:error, :shard_size_mismatch}
        end
    end
  end

  # --- algebra ---

  defp coeff(k, r, j), do: MdsCodec.gf_inv(bxor(k + r, j))

  defp gen_row(k, s) when s < k, do: for(j <- 0..(k - 1), do: if(j == s, do: 1, else: 0))
  defp gen_row(k, s), do: for(j <- 0..(k - 1), do: coeff(k, s - k, j))

  defp solve(k, chosen, size) do
    zero = :binary.copy(<<0>>, size)

    with {:ok, inv} <- invert(for {i, _} <- chosen, do: gen_row(k, i)) do
      shards = Enum.map(chosen, &elem(&1, 1))

      {:ok,
       for row <- inv do
         row
         |> Enum.zip(shards)
         |> Enum.reduce(zero, fn {c, s}, acc -> xor_bin(acc, mul_bin(c, s)) end)
       end}
    end
  end

  defp invert(rows) do
    k = length(rows)

    aug =
      for {row, i} <- Enum.with_index(rows) do
        row ++ for(j <- 0..(k - 1), do: if(i == j, do: 1, else: 0))
      end

    gauss_jordan(aug, 0, k)
  end

  defp gauss_jordan(rows, k, k), do: {:ok, Enum.map(rows, &Enum.drop(&1, k))}

  defp gauss_jordan(rows, col, k) do
    {top, rest} = Enum.split(rows, col)

    case Enum.split_while(rest, &(Enum.at(&1, col) == 0)) do
      {_, []} ->
        {:error, :singular_matrix}

      {zeros, [pivot | others]} ->
        pinv = MdsCodec.gf_inv(Enum.at(pivot, col))
        pivot = Enum.map(pivot, &MdsCodec.gf_mul(&1, pinv))

        elim = fn r ->
          f = Enum.at(r, col)

          if f == 0,
            do: r,
            else: Enum.zip_with(r, pivot, fn a, b -> bxor(a, MdsCodec.gf_mul(f, b)) end)
        end

        gauss_jordan(Enum.map(top, elim) ++ [pivot] ++ Enum.map(zeros ++ others, elim), col + 1, k)
    end
  end

  defp mul_bin(0, bin), do: :binary.copy(<<0>>, byte_size(bin))
  defp mul_bin(1, bin), do: bin
  defp mul_bin(c, bin), do: for(<<b <- bin>>, into: <<>>, do: <<MdsCodec.gf_mul(c, b)>>)

  defp xor_bin(a, b), do: :crypto.exor(a, b)
end
