defmodule Smalt.Aoq.TimerQuantumTest do
  use ExUnit.Case, async: true

  alias Smalt.Aoq.TimerQuantum

  describe "timer quantum check" do
    test "accepts 41.6667 ms frame interval at 1000 Hz tick rate" do
      assert :ok = TimerQuantum.check(41.6667, 1000)
    end

    test "red witness: refuses 41.6667 ms frame interval at 1 Hz tick rate with 0xE812" do
      assert {:error, 0xE812} = TimerQuantum.check(41.6667, 1)
    end
  end
end
