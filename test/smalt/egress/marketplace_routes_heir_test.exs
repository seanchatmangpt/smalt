defmodule Smalt.Egress.MarketplaceRoutesHeirTest do
  use ExUnit.Case, async: false
  import Plug.Test

  alias Smalt.Egress.MarketplaceRoutes

  @table :smalt_marketplace_saas

  setup do
    prev = Application.get_env(:smalt, :marketplace_saas)
    Application.put_env(:smalt, :marketplace_saas, enabled: true)

    on_exit(fn ->
      if is_nil(prev),
        do: Application.delete_env(:smalt, :marketplace_saas),
        else: Application.put_env(:smalt, :marketplace_saas, prev)
    end)

    :ok
  end

  defp hit do
    conn(:get, "/saas/subscriptions/nope") |> MarketplaceRoutes.call(MarketplaceRoutes.init([]))
  end

  # Bounded deadline poll: true iff `fun` stays true for the whole window.
  defp stable_for?(fun, window_ms) do
    deadline = System.monotonic_time(:millisecond) + window_ms
    stable_loop(fun, deadline)
  end

  defp stable_loop(fun, deadline) do
    cond do
      not fun.() -> false
      System.monotonic_time(:millisecond) >= deadline -> true
      true -> stable_loop(fun, deadline)
    end
  end

  test "concurrent first-use racers: table survives with a live owner" do
    tasks =
      for _ <- 1..16 do
        # each request runs in its own short-lived process, like a Bandit request process
        Task.async(fn -> hit().status end)
      end

    statuses = Task.await_many(tasks, 5_000)
    assert Enum.all?(statuses, &is_integer/1)

    # all requester processes are dead; the table must still exist
    assert :ets.info(@table) != :undefined
    owner = :ets.info(@table, :owner)
    assert Process.alive?(owner)
    refute owner == self()
  end

  test "create_table_with_heir/0 with the table existing hits the rescue and spawns nothing" do
    _ = hit()
    assert :ets.info(@table) != :undefined
    heir_before = :ets.info(@table, :heir)
    owner_before = :ets.info(@table, :owner)
    count_before = :erlang.system_info(:process_count)

    assert MarketplaceRoutes.create_table_with_heir() == :ok

    assert stable_for?(
             fn ->
               :erlang.system_info(:process_count) <= count_before and
                 :ets.info(@table, :heir) == heir_before and
                 :ets.info(@table, :owner) == owner_before
             end,
             100
           )
  end
end
