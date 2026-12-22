defmodule Smalt.Aoq.InitcwndBudgetTest do
  use ExUnit.Case, async: true

  alias Smalt.Aoq.InitcwndBudget

  @initcwnd_limit 14_600

  describe "evaluate/1" do
    test "accepts 13,414 B within 14,600 B initcwnd with 1,186 B headroom and 1 RTT" do
      result = InitcwndBudget.evaluate(ca_count: 0)

      assert result.flight_bytes == 13_414
      assert result.budget_bytes == @initcwnd_limit
      assert result.headroom_bytes == 1_186
      assert result.fits_in_initcwnd? == true
      assert result.rtts_required == 1
      assert result.status == :ok
    end

    test "flags 20,633 B as exceeding 14,600 B initcwnd and requiring 2 RTTs" do
      result = InitcwndBudget.evaluate(ca_count: 1)

      assert result.flight_bytes == 20_633
      assert result.budget_bytes == @initcwnd_limit
      assert result.headroom_bytes == 14_600 - 20_633
      assert result.fits_in_initcwnd? == false
      assert result.rtts_required == 2
      assert result.status == :exceeds_initcwnd
    end

    test "exact boundary 14,600 B fits with 0 B headroom and 14,601 B triggers 2 RTTs" do
      at_limit = InitcwndBudget.evaluate(extra_bytes: @initcwnd_limit - 13_414)
      assert at_limit.fits_in_initcwnd? == true
      assert at_limit.headroom_bytes == 0
      assert at_limit.rtts_required == 1

      over_limit = InitcwndBudget.evaluate(extra_bytes: @initcwnd_limit - 13_414 + 1)
      assert over_limit.fits_in_initcwnd? == false
      assert over_limit.headroom_bytes == -1
      assert over_limit.rtts_required == 2
    end
  end
end
