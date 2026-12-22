defmodule Smalt.Aoq.KishDeffPhysicsTest do
  use ExUnit.Case, async: true

  # Exact Kish design-effect (DEFF) sample-size targets for p = 10^-k (alpha = 0.05)
  # using integer ceiling arithmetic (zero float64 truncation).
  @n_4n 29_956
  @n_5n 299_572
  @n_6n 2_995_731
  @n_8n 299_573_226

  @deff_num 595
  @deff_den 100
  @n_eff_8n 1_782_460_695

  defp ceil_div(num, den) when is_integer(num) and is_integer(den) and num >= 0 and den > 0 do
    div(num + den - 1, den)
  end

  defp scale_by_deff(n, deff_num, deff_den) do
    ceil_div(n * deff_num, deff_den)
  end

  test "exact nine-scale sample sizes 4n, 5n, 6n, and 8n are strictly ordered positive integers" do
    assert @n_4n == 29_956
    assert @n_5n == 299_572
    assert @n_6n == 2_995_731
    assert @n_8n == 299_573_226

    assert @n_4n < @n_5n
    assert @n_5n < @n_6n
    assert @n_6n < @n_8n
  end

  test "DEFF = 5.95 scales 8n to exact N_eff_8n = 1_782_460_695 via integer arithmetic" do
    product = @n_8n * @deff_num
    assert product == 178_246_069_470
    assert rem(product, @deff_den) == 70

    n_eff_8n = scale_by_deff(@n_8n, @deff_num, @deff_den)
    assert is_integer(n_eff_8n)
    assert n_eff_8n == @n_eff_8n

    # Red witness: floor truncation under-provisions by 1 sample.
    assert div(product, @deff_den) == @n_eff_8n - 1
    assert n_eff_8n * @deff_den >= @n_8n * @deff_num
    assert (n_eff_8n - 1) * @deff_den < @n_8n * @deff_num
  end

  test "DEFF = 5.95 integer scaling preserves monotonicity across all nine-scales" do
    n_eff_4n = scale_by_deff(@n_4n, @deff_num, @deff_den)
    n_eff_5n = scale_by_deff(@n_5n, @deff_num, @deff_den)
    n_eff_6n = scale_by_deff(@n_6n, @deff_num, @deff_den)
    n_eff_8n = scale_by_deff(@n_8n, @deff_num, @deff_den)

    assert n_eff_4n > @n_4n
    assert n_eff_5n > @n_5n
    assert n_eff_6n > @n_6n
    assert n_eff_8n == @n_eff_8n

    assert n_eff_4n < n_eff_5n
    assert n_eff_5n < n_eff_6n
    assert n_eff_6n < n_eff_8n
  end
end
