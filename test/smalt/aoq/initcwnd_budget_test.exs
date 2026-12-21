defmodule Smalt.Aoq.InitcwndBudgetTest do
  use ExUnit.Case, async: true

  alias Smalt.Aoq.InitcwndBudget

  @initcwnd_limit 14_600

  describe "evaluate/1" do
    test "accepts 13,414 B within 14,600 B initcwnd with 1,186 B headroom and no extra RTT" do
      result = InitcwndBudget.evaluate(13_414)

      assert result.bytes == 13_414
      assert result.limit_bytes == @initcwnd_limit
      assert result.headroom_bytes == 1_186
      assert result.within_budget? == true
      assert result.extra_rtt? == false
    end

    test "flags 20,633 B as exceeding 14,600 B initcwnd and requiring an extra RTT" do
      result = InitcwndBudget.evaluate(20_633)

      assert result.bytes == 20_633
      assert result.limit_bytes == @initcwnd_limit
      assert result.headroom_bytes == 14_600 - 20_633
      assert result.within_budget? == false
      assert result.extra_rtt? == true
    end

    test "exact boundary 14,600 B fits with 0 B headroom and 14,601 B triggers extra RTT" do
      at_limit = InitcwndBudget.evaluate(@initcwnd_limit)
      assert at_limit.within_budget? == true
      assert at_limit.headroom_bytes == 0
      assert at_limit.extra_rtt? == false

      over_limit = InitcwndBudget.evaluate(@initcwnd_limit + 1)
      assert over_limit.within_budget? == false
      assert over_limit.headroom_bytes == -1
      assert over_limit.extra_rtt? == true
    end
  end
end
