defmodule Smalt.Raid.ReedSolomonTest do
  use ExUnit.Case, async: true

  alias Smalt.Raid.ReedSolomon, as: RS

  doctest Smalt.Raid.ReedSolomon

  @configs [{2, 4}, {3, 4}]
  @sizes [1, 7, 64]

  # --- helpers ---

  defp random_shards(k, size, seed) do
    st = :rand.seed_s(:exsss, {seed, k, size})

    {shards, _} =
      Enum.map_reduce(1..k, st, fn _, s ->
        {bin, s2} = :rand.bytes_s(size, s)
        {bin, s2}
      end)

    shards
  end

  defp combinations(_, 0), do: [[]]
  defp combinations([], _), do: []

  defp combinations([h | t], r),
    do: Enum.map(combinations(t, r - 1), &[h | &1]) ++ combinations(t, r)

  defp erase(shards, idxs) do
    shards |> Enum.with_index() |> Enum.map(fn {s, i} -> if i in idxs, do: nil, else: s end)
  end

  defp flip_byte(bin, pos) do
    <<pre::binary-size(pos), b, post::binary>> = bin
    <<pre::binary, Bitwise.bxor(b, 0x01), post::binary>>
  end

  # --- exhaustive recovery ---

  test "every erasure subset of up to n-k shards recovers byte-exact" do
    for {k, n} <- @configs, size <- @sizes, seed <- 1..3 do
      m = n - k
      data = random_shards(k, size, seed)
      {:ok, all} = RS.encode(data, m)

      assert length(all) == n
      assert Enum.take(all, k) == data, "data shards must be systematic (k=#{k})"

      for r <- 0..m, idxs <- combinations(Enum.to_list(0..(n - 1)), r) do
        assert {:ok, ^data} = RS.reconstruct(erase(all, idxs), k, m),
               "k=#{k} n=#{n} size=#{size} seed=#{seed} erased=#{inspect(idxs)}"
      end
    end
  end

  test "more than n-k missing shards returns insufficient_shards for every subset" do
    for {k, n} <- @configs do
      m = n - k
      {:ok, all} = RS.encode(random_shards(k, 16, 9), m)

      for r <- (m + 1)..n, idxs <- combinations(Enum.to_list(0..(n - 1)), r) do
        assert {:error, :insufficient_shards} = RS.reconstruct(erase(all, idxs), k, m),
               "k=#{k} erased=#{inspect(idxs)}"
      end
    end
  end

  # --- non-vacuity ---

  test "flipping one parity byte changes reconstructed data" do
    for {k, n} <- @configs do
      m = n - k
      data = random_shards(k, 32, 5)
      {:ok, all} = RS.encode(data, m)

      # control: untouched parity recovers the original with data shard 0 erased
      assert {:ok, ^data} = RS.reconstruct(erase(all, [0]), k, m)

      bad_parity = flip_byte(Enum.at(all, k), 3)
      refute bad_parity == Enum.at(all, k)
      corrupted = all |> List.replace_at(k, bad_parity) |> erase([0])

      assert {:ok, recovered} = RS.reconstruct(corrupted, k, m)
      refute recovered == data, "k=#{k}: corrupted parity must change recovered data"
      assert length(recovered) == k
    end
  end

  # --- boundaries ---

  test "k=1, m=2 recovers from any single surviving shard" do
    data = random_shards(1, 8, 4)
    {:ok, all} = RS.encode(data, 2)
    assert length(all) == 3

    for keep <- 0..2 do
      assert {:ok, ^data} = RS.reconstruct(erase(all, Enum.to_list(0..2) -- [keep]), 1, 2)
    end
  end

  test "k+m == 255 is accepted and recovers from the last k shards" do
    k = 200
    m = 55
    data = random_shards(k, 1, 11)
    assert {:ok, all} = RS.encode(data, m)
    assert length(all) == 255

    assert {:ok, ^data} = RS.reconstruct(erase(all, Enum.to_list(0..(m - 1))), k, m)
    assert {:error, :too_many_shards} = RS.encode(data, m + 1)
  end

  test "improper lists are refused with invalid_shard, never raise" do
    assert {:error, :invalid_shard} = RS.reconstruct([nil | :a], 1, 1)
    assert {:error, :invalid_shard} = RS.reconstruct(["ab", "cd" | :tail], 1, 1)
    assert {:error, :invalid_shard} = RS.encode(["ab" | "cd"], 2)
    assert {:error, :invalid_shard} = RS.encode(["ab", "cd" | :tail], 2)
  end

  # --- malformed inputs: typed errors, never raise ---

  test "encode rejects malformed input with typed errors" do
    assert {:error, :invalid_k} = RS.encode([], 2)
    assert {:error, :invalid_parity_count} = RS.encode(["ab", "cd"], 0)
    assert {:error, :invalid_parity_count} = RS.encode(["ab", "cd"], -1)
    assert {:error, :shard_size_mismatch} = RS.encode(["ab", "c"], 2)
    assert {:error, :empty_shard} = RS.encode(["", ""], 2)
    assert {:error, :invalid_shard} = RS.encode(["ab", 5], 2)
    assert {:error, :invalid_shard} = RS.encode(["ab", nil], 2)
    assert {:error, :invalid_shard} = RS.encode("ab", 2)
    assert {:error, :invalid_shard} = RS.encode(["ab", "cd"], :two)
    assert {:error, :too_many_shards} = RS.encode(List.duplicate("a", 254), 2)
  end

  test "reconstruct rejects malformed input with typed errors" do
    {:ok, [_, _, p0, p1] = all} = RS.encode(["abcd", "efgh"], 2)

    assert {:error, :invalid_k} = RS.reconstruct(all, 0, 4)
    assert {:error, :invalid_parity_count} = RS.reconstruct(all, 2, 0)
    assert {:error, :too_many_shards} = RS.reconstruct(List.duplicate("a", 256), 200, 56)
    assert {:error, :shard_count_mismatch} = RS.reconstruct(Enum.take(all, 3), 2, 2)
    assert {:error, :shard_count_mismatch} = RS.reconstruct(all ++ ["abcd"], 2, 2)
    assert {:error, :shard_size_mismatch} = RS.reconstruct([nil, "ab", p0, p1], 2, 2)
    assert {:error, :empty_shard} = RS.reconstruct([nil, nil, "", p1], 2, 2)
    assert {:error, :invalid_shard} = RS.reconstruct([nil, 7, p0, p1], 2, 2)
    assert {:error, :invalid_shard} = RS.reconstruct([nil, :x, p0, p1], 2, 2)
    assert {:error, :invalid_shard} = RS.reconstruct("notalist", 2, 2)
    assert {:error, :invalid_shard} = RS.reconstruct(all, :two, 2)
    assert {:error, :insufficient_shards} = RS.reconstruct([nil, nil, nil, nil], 2, 2)
  end
end
