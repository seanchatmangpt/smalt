defmodule Smalt.Aoq.SamplePhysics do
  @moduledoc """
  Exact integer sample-size physics for AoQ zero-defect verification.

  Provides fail-closed lookup of the exact binomial zero-failure i.i.d. sample
  size `n_iid(k, confidence)` satisfying `((k - 1) / k)^n <= 1 - confidence`
  for `k in [3, 4, 5, 6, 7, 8, 9, 11]` at confidence levels `0.95` and `0.99`,
  plus integer-ceiling design-effect adjustment `n_eff/2` without floating-point
  rounding drift.
  """

  @supported_k [3, 4, 5, 6, 7, 8, 9, 11]
  @supported_confidence [0.95, 0.99]

  @n_iid_table %{
    {3, 0.95} => 8,
    {4, 0.95} => 11,
    {5, 0.95} => 14,
    {6, 0.95} => 17,
    {7, 0.95} => 20,
    {8, 0.95} => 23,
    {9, 0.95} => 26,
    {11, 0.95} => 32,
    {3, 0.99} => 12,
    {4, 0.99} => 17,
    {5, 0.99} => 21,
    {6, 0.99} => 26,
    {7, 0.99} => 30,
    {8, 0.99} => 35,
    {9, 0.99} => 40,
    {11, 0.99} => 49
  }

  @doc """
  Returns the list of supported `k` values.
  """
  @spec supported_k() :: [pos_integer()]
  def supported_k, do: @supported_k

  @doc """
  Returns the list of supported confidence levels.
  """
  @spec supported_confidence() :: [float()]
  def supported_confidence, do: @supported_confidence

  @doc """
  Returns the exact integer i.i.d. zero-failure sample size `ceil(ln(1 - c) / ln(1 - 1 / k))`
  for `k in [3, 4, 5, 6, 7, 8, 9, 11]` and `confidence` in `[0.95, 0.99]`.

  Fails closed with `{:error, :unsupported_k}` or `{:error, :unsupported_confidence}`
  for any other input.
  """
  @spec n_iid(integer(), float()) ::
          {:ok, pos_integer()} | {:error, :unsupported_k | :unsupported_confidence}
  def n_iid(k, confidence) when k in @supported_k and confidence in @supported_confidence do
    {:ok, Map.fetch!(@n_iid_table, {k, confidence})}
  end

  def n_iid(k, _confidence) when k not in @supported_k do
    {:error, :unsupported_k}
  end

  def n_iid(_k, _confidence) do
    {:error, :unsupported_confidence}
  end

  @doc """
  Computes the integer ceiling of `n_iid * DEFF` using exact integer arithmetic.

  Accepts either:
  - `deff` as a `{num, den}` tuple of positive integers with `num >= den` (`DEFF >= 1`)
  - `deff_bps` as an integer in basis points with `deff_bps >= 10_000` (`1.0 == 10_000 bps`)

  Fails closed with `{:error, :invalid_n_iid}` or `{:error, :invalid_deff}` on invalid inputs.
  """
  @spec n_eff(integer(), integer() | {integer(), integer()}) ::
          {:ok, pos_integer()} | {:error, :invalid_n_iid | :invalid_deff}
  def n_eff(n_iid, _deff) when not is_integer(n_iid) or n_iid <= 0 do
    {:error, :invalid_n_iid}
  end

  def n_eff(n_iid, {num, den})
      when is_integer(num) and is_integer(den) and den > 0 and num >= den do
    {:ok, div(n_iid * num + den - 1, den)}
  end

  def n_eff(n_iid, deff_bps) when is_integer(deff_bps) and deff_bps >= 10_000 do
    {:ok, div(n_iid * deff_bps + 9_999, 10_000)}
  end

  def n_eff(_n_iid, _deff) do
    {:error, :invalid_deff}
  end
end
