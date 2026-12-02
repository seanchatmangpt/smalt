defmodule Smalt.Powl2.SbRulesDlqCapTest do
  use ExUnit.Case, async: false

  alias Smalt.Powl2.ServiceBusRuleManager, as: M

  @cap 5
  @extra 7

  setup do
    if :ets.info(M.dlq(), :size) == :undefined do
      start_supervised!(M)
    end

    prev = Application.get_env(:smalt, :sb_dlq_max)
    Application.put_env(:smalt, :sb_dlq_max, @cap)

    on_exit(fn ->
      case prev do
        nil -> Application.delete_env(:smalt, :sb_dlq_max)
        v -> Application.put_env(:smalt, :sb_dlq_max, v)
      end
    end)

    M.dlq_clear()
    :ok
  end

  test "default cap is 100_000 when unset" do
    Application.delete_env(:smalt, :sb_dlq_max)
    assert M.dlq_max() == 100_000
  end

  test "below cap nothing is evicted" do
    for i <- 1..(@cap - 1), do: assert({:dlq, [], _} = M.publish("dlqcap-none", %{message_id: i}))
    assert length(M.dlq_rows()) == @cap - 1
  end

  test "poison flood keeps table at cap with newest retained" do
    total = @cap + @extra

    for i <- 1..total do
      assert {:dlq, [], _key} = M.publish("dlqcap-none", %{message_id: i, body: "p#{i}"})
    end

    assert :ets.info(M.dlq(), :size) == @cap
    ids = Enum.map(M.dlq_rows(), fn {_k, _t, m} -> m.message_id end)
    assert ids == Enum.to_list((total - @cap + 1)..total)
  end
end
