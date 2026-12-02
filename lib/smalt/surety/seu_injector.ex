defmodule Smalt.Surety.SeuInjector do
  @moduledoc """
  Deterministic seeded single-event-upset (SEU) injector.

  Flips exactly one bit of a binary. Randomness comes from an explicit
  `:rand` state (`:exsss`) threaded by the caller; no global process state
  is read or written. The same seed and input always yield the same upset.

  ## Examples

      iex> s = Smalt.Surety.SeuInjector.new(42)
      iex> {:ok, out, idx, _s} = Smalt.Surety.SeuInjector.inject(<<0, 0>>, s)
      iex> {byte_size(out), idx in 0..15}
      {2, true}

      iex> Smalt.Surety.SeuInjector.inject(<<>>, Smalt.Surety.SeuInjector.new(1))
      {:error, :empty_binary}
  """

  @opaque state :: :rand.state()

  @spec new(integer()) :: state()
  def new(seed) when is_integer(seed), do: :rand.seed_s(:exsss, seed)

  @spec inject(binary(), state()) ::
          {:ok, binary(), non_neg_integer(), state()} | {:error, :empty_binary}
  def inject(<<>>, _state), do: {:error, :empty_binary}

  def inject(bin, state) when is_binary(bin) do
    bits = bit_size(bin)
    {n, state2} = :rand.uniform_s(bits, state)
    idx = n - 1
    <<pre::bitstring-size(idx), b::1, rest::bitstring>> = bin
    flipped = Bitwise.bxor(b, 1)
    {:ok, <<pre::bitstring, flipped::1, rest::bitstring>>, idx, state2}
  end
end
