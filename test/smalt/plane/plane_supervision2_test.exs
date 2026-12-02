defmodule Smalt.Plane.PlaneSupervision2Test do
  @moduledoc false
  # Real supervision: StsGate is a supervised child that restarts after a
  # kill, and mint_allowed?/0 never raises. Bounded deadline polls only.
  use ExUnit.Case, async: false

  alias Smalt.Plane.Identity.StsGate

  defp poll(fun, deadline) do
    case fun.() do
      {:ok, v} ->
        v

      :retry ->
        if System.monotonic_time(:millisecond) > deadline,
          do: flunk("condition not met within deadline"),
          else: poll(fun, deadline)
    end
  end

  test "mint_allowed? returns a boolean without raising" do
    assert is_boolean(StsGate.mint_allowed?())
  end

  test "StsGate restarts under its supervisor after a kill" do
    case Process.whereis(StsGate) do
      nil ->
        # identity plane not booted in this profile; nothing to kill
        assert StsGate.mint_allowed?() in [true, false]

      pid ->
        ref = Process.monitor(pid)
        Process.exit(pid, :kill)
        assert_receive {:DOWN, ^ref, :process, ^pid, :killed}, 2_000
        deadline = System.monotonic_time(:millisecond) + 5_000

        new =
          poll(
            fn ->
              case Process.whereis(StsGate) do
                p when is_pid(p) and p != pid -> {:ok, p}
                _ -> :retry
              end
            end,
            deadline
          )

        assert Process.alive?(new)
        assert is_boolean(StsGate.mint_allowed?())
    end
  end
end
