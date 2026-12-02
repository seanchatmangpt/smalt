defmodule Smalt.ApimWindowPruneTest do
  use ExUnit.Case, async: true

  test "prune deletes only same-scope rows from earlier windows" do
    t = :ets.new(:apim_prune_test, [:set, :public])
    ip = {127, 0, 0, 1}
    :ets.insert(t, {{"s", ip, 1}, 3})
    :ets.insert(t, {{"s", {10, 0, 0, 2}, 2}, 1})
    :ets.insert(t, {{"s", ip, 5}, 1})
    :ets.insert(t, {{"other", ip, 1}, 9})

    assert 2 = Smalt.Apim.prune_previous_windows(t, "s", 5)

    assert :ets.lookup(t, {"s", ip, 5}) == [{{"s", ip, 5}, 1}]
    assert :ets.lookup(t, {"other", ip, 1}) == [{{"other", ip, 1}, 9}]
    assert :ets.info(t, :size) == 2
  end
end
