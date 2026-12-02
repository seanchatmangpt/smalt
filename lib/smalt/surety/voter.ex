defmodule Smalt.Surety.Voter do
  @moduledoc """
  Software-only 2-of-3 (TMR) majority voter over binary outputs.

  Returns `{:ok, value}` when at least two of the three replicas agree
  byte-for-byte, `{:error, :no_majority}` when all three differ, and
  `{:error, :invalid_input}` when any replica is not a binary. Never raises.

  Hardware HIL is out of scope (BLOCKED B12).

  ## Examples

      iex> Smalt.Surety.Voter.vote(<<1>>, <<1>>, <<1>>)
      {:ok, <<1>>}

      iex> Smalt.Surety.Voter.vote(<<1>>, <<9>>, <<1>>)
      {:ok, <<1>>}

      iex> Smalt.Surety.Voter.vote(<<1>>, <<2>>, <<3>>)
      {:error, :no_majority}

      iex> Smalt.Surety.Voter.vote(<<1>>, :x, <<1>>)
      {:error, :invalid_input}
  """

  @type result :: {:ok, binary()} | {:error, :no_majority | :invalid_input}

  @spec vote(binary(), binary(), binary()) :: result()
  def vote(a, b, c) when is_binary(a) and is_binary(b) and is_binary(c) do
    cond do
      a == b -> {:ok, a}
      a == c -> {:ok, a}
      b == c -> {:ok, b}
      true -> {:error, :no_majority}
    end
  end

  def vote(_a, _b, _c), do: {:error, :invalid_input}
end
