defmodule Smalt.Surety.SeuInjectorTest do
  use ExUnit.Case, async: true
  doctest Smalt.Surety.SeuInjector

  alias Smalt.Surety.SeuInjector

  defp hamming(a, b) do
    Enum.zip(:binary.bin_to_list(a), :binary.bin_to_list(b))
    |> Enum.map(fn {x, y} -> popcount(Bitwise.bxor(x, y)) end)
    |> Enum.sum()
  end

  defp popcount(0), do: 0
  defp popcount(n), do: Bitwise.band(n, 1) + popcount(Bitwise.bsr(n, 1))

  test "same seed yields identical upset" do
    bin = :binary.copy(<<0xA5>>, 16)
    {:ok, o1, i1, _} = SeuInjector.inject(bin, SeuInjector.new(1234))
    {:ok, o2, i2, _} = SeuInjector.inject(bin, SeuInjector.new(1234))
    assert {o1, i1} == {o2, i2}
  end

  test "different seeds eventually produce different upsets" do
    bin = :binary.copy(<<0>>, 32)

    idxs =
      for seed <- 1..64 do
        {:ok, _o, idx, _} = SeuInjector.inject(bin, SeuInjector.new(seed))
        idx
      end

    assert length(Enum.uniq(idxs)) >= 4
  end

  test "flips exactly one bit, at the reported index, across many seeds" do
    bin = <<0xFF, 0x00, 0x5A, 0xC3>>

    for seed <- 1..200 do
      {:ok, out, idx, _} = SeuInjector.inject(bin, SeuInjector.new(seed))
      assert byte_size(out) == byte_size(bin)
      assert hamming(bin, out) == 1
      assert idx in 0..(bit_size(bin) - 1)
      <<_::bitstring-size(idx), ob::1, _::bitstring>> = out
      <<_::bitstring-size(idx), bb::1, _::bitstring>> = bin
      assert Bitwise.bxor(ob, bb) == 1
    end
  end

  test "threaded state advances deterministically" do
    bin = :binary.copy(<<0>>, 8)

    run = fn seed ->
      {:ok, a1, _, s1} = SeuInjector.inject(bin, SeuInjector.new(seed))
      {:ok, a2, _, _} = SeuInjector.inject(bin, s1)
      {a1, a2}
    end

    pairs = for seed <- 1..20, do: run.(seed)

    assert pairs == for(seed <- 1..20, do: run.(seed))
    assert Enum.any?(pairs, fn {a1, a2} -> a1 != a2 end)
  end

  test "empty binary is a typed error" do
    assert SeuInjector.inject(<<>>, SeuInjector.new(1)) == {:error, :empty_binary}
  end
end
