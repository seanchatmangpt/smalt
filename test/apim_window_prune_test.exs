defmodule Smalt.ApimWindowPruneTest do
  use ExUnit.Case, async: true

  test "prune deletes only same-scope and same-window_s rows from earlier windows" do
    t = :ets.new(:apim_prune_test, [:set, :public])
    ip = {127, 0, 0, 1}
    :ets.insert(t, {{"s", 60, ip, 1}, 3})
    :ets.insert(t, {{"s", 60, {10, 0, 0, 2}, 2}, 1})
    :ets.insert(t, {{"s", 60, ip, 5}, 1})
    :ets.insert(t, {{"s", 300, ip, 1}, 7})
    :ets.insert(t, {{"other", 60, ip, 1}, 9})

    assert 2 = Smalt.Apim.prune_previous_windows(t, "s", 60, 5)

    assert :ets.lookup(t, {"s", 60, ip, 5}) == [{{"s", 60, ip, 5}, 1}]
    assert :ets.lookup(t, {"s", 300, ip, 1}) == [{{"s", 300, ip, 1}, 7}]
    assert :ets.lookup(t, {"other", 60, ip, 1}) == [{{"other", 60, ip, 1}, 9}]
    assert :ets.info(t, :size) == 3
  end
end
