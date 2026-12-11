# GAP-040 — Smalt.Plane.DeferredReactor courts (the Reactor replacement for the
# hand-rolled ListenerDeferral chain).
#
# Chicago: real OTP supervisors and real Agent children, real Reactor runs. The
# "owners" handed to the reactor are real start functions over a real private
# Supervisor (a hand-written real implementation of the owner interface, not a
# mock); assertions are on the supervisor's final child set.
#
#   1. success: control {:ok, :none} is a no-op; integration + mcp children end
#      up started, in that order.
#   2. compensation: when the third step errors, the two earlier started
#      children are undone — the supervisor ends EMPTY.
#   3. Red Witness: the SAME failing chain over a step module WITHOUT undo leaks
#      both children — the leaked set the compensation court would catch.
#   4. production wiring: ControlSupervisor.start_deferred_listener/0 is the
#      documented no-op and default_targets/0 names the three owners in order.
#
# Context: solo.

defmodule Smalt.DeferredReactorTest.LeakyStart do
  @moduledoc false
  # Same run/3 as StartListener but deliberately NO undo/4 (the planted fault).
  use Reactor.Step

  @impl true
  def run(%{target: {supervisor, start_fun}}, _context, _options) do
    case start_fun.() do
      {:ok, :none} -> {:ok, :none}
      {:ok, pid} -> {:ok, {supervisor, pid}}
      {:error, reason} -> {:error, reason}
    end
  end

  @impl true
  def compensate(_reason, _arguments, _context, _options), do: :ok
end

defmodule Smalt.DeferredReactorTest.LeakyChain do
  @moduledoc false
  use Reactor

  input(:control)
  input(:integration)
  input(:mcp)

  step :start_control, Smalt.DeferredReactorTest.LeakyStart do
    argument(:target, input(:control))
  end

  step :start_integration, Smalt.DeferredReactorTest.LeakyStart do
    argument(:target, input(:integration))
    argument(:prior, result(:start_control))
  end

  step :start_mcp, Smalt.DeferredReactorTest.LeakyStart do
    argument(:target, input(:mcp))
    argument(:prior, result(:start_integration))
  end

  return(:start_mcp)
end

defmodule Smalt.DeferredReactorTest do
  use ExUnit.Case, async: false

  alias Smalt.DeferredReactorTest.LeakyChain
  alias Smalt.Plane.DeferredReactor

  # A real private owner supervisor per test.
  setup do
    name = :"deferred_owner_#{System.unique_integer([:positive])}"

    start_supervised!(%{
      id: name,
      type: :supervisor,
      start: {Supervisor, :start_link, [[], [strategy: :one_for_one, name: name]]}
    })

    {:ok, owner: name}
  end

  defp starter(owner, id) do
    fn ->
      Supervisor.start_child(owner, %{id: id, start: {Agent, :start_link, [fn -> id end]}})
    end
  end

  defp child_ids(owner),
    do: owner |> Supervisor.which_children() |> Enum.map(&elem(&1, 0)) |> Enum.sort()

  defp failing, do: fn -> {:error, :boom} end
  defp none, do: fn -> {:ok, :none} end

  test "success: :none is a no-op, the other owners' children start", %{owner: owner} do
    targets = %{
      control: {owner, none()},
      integration: {owner, starter(owner, :integration)},
      mcp: {owner, starter(owner, :mcp)}
    }

    assert {:ok, {^owner, pid}} = DeferredReactor.start_all(targets)
    assert is_pid(pid)
    assert child_ids(owner) == [:integration, :mcp]
  end

  test "compensation: a failing last step undoes the earlier started children", %{owner: owner} do
    targets = %{
      control: {owner, starter(owner, :control)},
      integration: {owner, starter(owner, :integration)},
      mcp: {owner, failing()}
    }

    assert {:error, _} = DeferredReactor.start_all(targets)
    assert child_ids(owner) == [], "earlier children were not undone"
  end

  test "compensation: a failing middle step undoes the first, never starts the last",
       %{owner: owner} do
    targets = %{
      control: {owner, starter(owner, :control)},
      integration: {owner, failing()},
      mcp: {owner, starter(owner, :mcp)}
    }

    assert {:error, _} = DeferredReactor.start_all(targets)
    assert child_ids(owner) == []
  end

  test "Red Witness: without undo the same failing chain leaks both children", %{owner: owner} do
    inputs = %{
      control: {owner, starter(owner, :control)},
      integration: {owner, starter(owner, :integration)},
      mcp: {owner, failing()}
    }

    assert {:error, _} = Reactor.run(LeakyChain, inputs, %{}, async?: false)
    assert child_ids(owner) == [:control, :integration]
  end

  test "production wiring: control is the documented no-op, owners are in start order" do
    assert Smalt.Plane.ControlSupervisor.start_deferred_listener() == {:ok, :none}

    targets = DeferredReactor.default_targets()
    assert {Smalt.Plane.ControlSupervisor, _} = targets.control
    assert {Smalt.Plane.IntegrationSupervisor, _} = targets.integration
    assert {Smalt.Application.DeferredListeners, _} = targets.mcp
  end
end
