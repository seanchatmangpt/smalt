defmodule Smalt.POWL2.ChangeFeedTrimTest do
  use ExUnit.Case, async: false

  alias Smalt.POWL2.ChangeFeed

  setup do
    prev = Application.get_env(:smalt, :change_feed_retain)
    Application.put_env(:smalt, :change_feed_retain, 5)

    on_exit(fn ->
      if prev == nil,
        do: Application.delete_env(:smalt, :change_feed_retain),
        else: Application.put_env(:smalt, :change_feed_retain, prev)
    end)

    base = :"cf_trim_#{System.unique_integer([:positive])}"
    {:ok, pid} = ChangeFeed.start_link(base: base)
    on_exit(fn -> if Process.alive?(pid), do: :gen_statem.stop(pid) end)
    {:ok, feed: base}
  end

  defp cdc_seqs(feed) do
    {_state, data} = :sys.get_state(feed)
    data.cdc |> :ets.tab2list() |> Enum.map(&elem(&1, 0)) |> Enum.sort()
  end

  defp collect(acc \\ []) do
    receive do
      {:cdc_batch, _from, _to, events} -> collect(acc ++ events)
    after
      0 -> acc
    end
  end

  test "delivered rows beyond retain are trimmed; recent rows remain for resume", %{feed: feed} do
    :ok = ChangeFeed.subscribe(feed)
    for i <- 1..20, do: {:ok, _, _} = ChangeFeed.put_item(feed, "pk", "id#{i}", %{i: i})
    assert ChangeFeed.watermark(feed) == 20

    assert cdc_seqs(feed) == Enum.to_list(16..20)

    # Resume from a recent seq: rows > 17 are all still present and correct.
    {_state, data} = :sys.get_state(feed)

    resumed =
      :ets.select(data.cdc, [
        {{:"$1", :"$2", :"$3", :"$4", :"$5"}, [{:>, :"$1", 17}], [{{:"$1", :"$4"}}]}
      ])
      |> Enum.sort()

    assert resumed == [{18, "id18"}, {19, "id19"}, {20, "id20"}]
  end

  test "undelivered rows are never trimmed; resume delivers every event", %{feed: feed} do
    :ok = ChangeFeed.subscribe(feed)
    :ok = ChangeFeed.pause(feed)
    for i <- 1..12, do: {:ok, _, _} = ChangeFeed.put_item(feed, "pk", "id#{i}", %{i: i})
    assert ChangeFeed.watermark(feed) == 12
    assert cdc_seqs(feed) == Enum.to_list(1..12)

    :ok = ChangeFeed.resume(feed)
    assert ChangeFeed.watermark(feed) == 12

    assert collect() |> Enum.map(&elem(&1, 0)) == Enum.to_list(1..12)
    assert cdc_seqs(feed) == Enum.to_list(8..12)
  end

  test "below the cap nothing is trimmed", %{feed: feed} do
    :ok = ChangeFeed.subscribe(feed)
    for i <- 1..4, do: {:ok, _, _} = ChangeFeed.put_item(feed, "pk", "id#{i}", %{i: i})
    assert ChangeFeed.watermark(feed) == 4
    assert cdc_seqs(feed) == [1, 2, 3, 4]
  end
end
