defmodule Smalt.Aoq.SamplePhysicsTest do
  use ExUnit.Case, async: true

  # Exact zero-failure sample sizes for alpha = 0.05 (C = 0.95) across 3n..11n:
  # n_k = ceil(ln(1 - 0.95) / ln(1 - 10^-k))
  @nine_scale_c95 [
    {3, 2_995},
    {4, 29_956},
    {5, 299_572},
    {6, 2_995_731},
    {7, 29_957_322},
    {8, 299_573_226},
    {9, 2_995_732_273},
    {10, 29_957_322_735},
    {11, 299_573_227_354}
  ]

  @deff_num 595
  @deff_den 100
  @n_8n 299_573_226
  @n_eff_8n 1_782_460_695

  # ln(0.05) and ln(0.01) constants for zero-failure rule-of-k bounds.
  @ln_alpha_05 :math.log(0.05)
  @ln_alpha_01 :math.log(0.01)

  defp ceil_div(num, den) when is_integer(num) and is_integer(den) and num >= 0 and den > 0 do
    div(num + den - 1, den)
  end

  defp scale_by_deff(n, deff_num, deff_den) do
    ceil_div(n * deff_num, deff_den)
  end

  defp zero_failure_n(ln_alpha, k) do
    p = :math.pow(10, -k)
    ceil(ln_alpha / :math.log(1.0 - p))
  end

  test "nine-scale sample sizes 3n..11n are strictly increasing and match exact C=0.95 table" do
    assert length(@nine_scale_c95) == 9
    assert List.first(@nine_scale_c95) == {3, 2_995}
    assert List.last(@nine_scale_c95) == {11, 299_573_227_354}

    @nine_scale_c95
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.each(fn [{k1, n1}, {k2, n2}] ->
      assert k2 == k1 + 1
      assert n1 > 0
      assert n2 > n1
    end)

    # Verify analytic agreement on scales where float64 has ample mantissa precision.
    for {k, expected} <- Enum.filter(@nine_scale_c95, fn {k, _} -> k <= 6 end) do
      computed = zero_failure_n(@ln_alpha_05, k)
      assert computed == expected
      assert :math.pow(1.0 - :math.pow(10, -k), expected) <= 0.05
    end
  end

  test "C = 0.99 zero-failure sample sizes strictly exceed C = 0.95 for 3n..6n" do
    for {k, n_c95} <- Enum.filter(@nine_scale_c95, fn {k, _} -> k <= 6 end) do
      n_c99 = zero_failure_n(@ln_alpha_01, k)
      assert is_integer(n_c99)
      assert n_c99 > n_c95
      assert :math.pow(1.0 - :math.pow(10, -k), n_c99) <= 0.01
    end
  end

  test "DEFF = 5.95 scales 8n = 299_573_226 to exact N_eff = 1_782_460_695" do
    product = @n_8n * @deff_num
    assert product == 178_246_069_470
    assert rem(product, @deff_den) == 70

    n_eff = scale_by_deff(@n_8n, @deff_num, @deff_den)
    assert is_integer(n_eff)
    assert n_eff == @n_eff_8n

    # Red witness: floor truncation under-provisions by 1 sample.
    assert div(product, @deff_den) == @n_eff_8n - 1
    assert n_eff * @deff_den >= @n_8n * @deff_num
    assert (n_eff - 1) * @deff_den < @n_8n * @deff_num
  end
end
