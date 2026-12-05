defmodule Smalt.Egress.ThrottleBucketCapTest do
  use ExUnit.Case, async: false

  alias Smalt.Egress.ThrottlePlug

  setup do
    ThrottlePlug.reset!()
    prev = Application.get_env(:smalt, :throttle_bucket_cap)

    on_exit(fn ->
      if prev == nil do
        Application.delete_env(:smalt, :throttle_bucket_cap)
      else
        Application.put_env(:smalt, :throttle_bucket_cap, prev)
      end

      ThrottlePlug.reset!()
    end)

    :ok
  end

  test "over cap, unknown keys collapse into one :other bucket per plane" do
    Application.put_env(:smalt, :throttle_bucket_cap, 3)

    for k <- ["a", "b", "c"], do: assert({true, 0} = ThrottlePlug.take_token(:storage, k, 1, 100, 0))
    assert :ets.info(:smalt_throttle_buckets, :size) == 3

    for k <- ["d", "e", "f", "g"], do: ThrottlePlug.take_token(:storage, k, 1, 100, 0)

    # one new :other bucket, no per-key growth
    assert :ets.info(:smalt_throttle_buckets, :size) == 4
    assert [{_, tokens, _}] = :ets.lookup(:smalt_throttle_buckets, {:storage, :other})
    assert tokens == 100 * 1000 - 4 * 1000
    assert :ets.lookup(:smalt_throttle_buckets, {:storage, "d"}) == []

    # existing buckets keep their own state
    assert {true, 0} = ThrottlePlug.take_token(:storage, "a", 1, 100, 0)

    # other plane gets its own :other bucket
    ThrottlePlug.take_token(:sb, "zzz", 1, 100, 0)
    assert :ets.lookup(:smalt_throttle_buckets, {:sb, :other}) != []
  end
end
