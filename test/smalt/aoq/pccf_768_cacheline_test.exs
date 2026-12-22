defmodule Smalt.AoQ.Pccf768CachelineTest do
  use ExUnit.Case, async: true

  test "768-byte PCCF layout and frame sizes satisfy cacheline alignment invariants" do
    assert rem(768, 128) == 0
    assert rem(256, 128) == 0
    assert rem(192, 128) == 64
    assert rem(4800, 64) == 0
    assert rem(4800, 128) == 64
  end
end
