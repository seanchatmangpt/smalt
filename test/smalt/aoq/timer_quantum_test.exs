defmodule Smalt.Aoq.TimerQuantumTest do
  use ExUnit.Case, async: true

  alias Smalt.Aoq.TimerQuantum

  describe "timer quantum check" do
    test "accepts <= 0.1 ns/op effective quantum (e.g. 100 ns over 1000 ops)" do
      assert {:ok, quantum} = TimerQuantum.check_resolution(100, 1000)
      assert quantum <= TimerQuantum.max_quantum_ns_per_op()
    end

    test "red witness: refuses > 0.1 ns/op effective quantum with 0xE812" do
      assert {:error, {:refusal, 0xE812, :timer_quantum_exceeded}} =
               TimerQuantum.check_resolution(1_000_000, 1000)
    end
  end
end
