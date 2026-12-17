# WO-32 control-plane boot court (v26.10.31 cordon/cutover).
#
# Post-cordon expectations, against the REAL booted app tree (mix test
# self-boots :smalt; no mocks — Chicago). The isolated control-only boot leg
# (terminate ControlSupervisor + restart under planes=[:control]) is NOT
# exercised here: the control-only store_child prepends Smalt.Store, a named
# singleton already running under DataSupervisor in the test boot, so a
# [:control] restart would double-start Store and fail the tree. Real
# observables instead: live child-id inspection, a real :gen_tcp connect
# probe on the arm port, real Smalt.Planes.resolve/0 under
# SMALT_PLANES=control.
defmodule Internal.WO32.ControlBootCourtTest do
  use ExUnit.Case, async: false

  @sup Smalt.Plane.ControlSupervisor

  setup do
    prior = System.get_env("SMALT_PLANES")

    on_exit(fn ->
      if prior do
        System.put_env("SMALT_PLANES", prior)
      else
        System.delete_env("SMALT_PLANES")
      end
    end)

    :ok
  end

  # Ruling (wave-1 L3, honored by WO-32): the LRO record state machine is
  # vendor-neutral core and its Sweeper/Notifier single-writers STAY. Only
  # the ARM ROUTER LISTENER leaves — so the cordon assert refuses Router/
  # Bandit children, NOT the literal module prefix ArmGateway (which the
  # two LRO single-writer ids legitimately carry).
  test "control plane holds zero ArmGateway ROUTER/LISTENER children" do
    ids = child_ids()

    refute Enum.any?(ids, fn id -> inspect(id) =~ "Bandit" end),
           "listener children survived the cordon: #{inspect(ids)}"

    assert Smalt.ArmGateway.LRO.Sweeper in ids,
           "LRO Sweeper (core state-machine single-writer) missing: #{inspect(ids)}"

    assert Smalt.ArmGateway.LRO.Notifier in ids,
           "LRO Notifier (core state-machine single-writer) missing: #{inspect(ids)}"

    refute Enum.any?(ids, fn id -> inspect(id) =~ "Router" end),
           "ARM router child survived the cordon: #{inspect(ids)}"
  end

  test "standards admission engine is a control-plane child" do
    ids = child_ids()

    assert Enum.any?(ids, fn id -> inspect(id) =~ "PoshEngine" end),
           "Posh admission engine child missing from control plane: #{inspect(ids)}"
  end

  # W27 retarget (O23 repair registry item 2): the former leg pinned the
  # cordon-era REFUSAL on the arm port — true only while nothing served the
  # wire face. The test-only rig (test/support/arm_front_door_rig.ex, booted
  # by test_helper) restores that face for the suite, so the post-rig law is
  # OWNERSHIP: the port really accepts, the owning process is the rig (never
  # a ControlSupervisor descendant), and the rig owns the same port the
  # courts read. The cordon substance stays fenced fail-closed: the child-id
  # asserts above refuse Bandit/Router children, and the descendant walk
  # below refuses a rig pid anywhere under the control plane.
  test "arm port listener is owned by the test rig, not the BEAM app tree" do
    port = Smalt.Config.arm_port()

    assert {:ok, sock} = :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false], 250)
    :gen_tcp.close(sock)

    rig_pid = Process.whereis(SmaltTest.ArmFrontDoorRig)

    assert is_pid(rig_pid) and Process.alive?(rig_pid),
           "arm front door rig not running: #{inspect(rig_pid)}"

    control_descendants = descendant_pids(@sup)

    refute rig_pid in control_descendants,
           "arm listener owned by an app-tree process: #{inspect(Enum.take(control_descendants, 5))}"

    assert SmaltTest.ArmFrontDoorRig.bound_port() == port,
           "rig bound a different port than the courts read"
  end

  test "SMALT_PLANES=control resolves to [:control]" do
    System.put_env("SMALT_PLANES", "control")

    assert Smalt.Planes.resolve() == [:control]
  end

  defp child_ids do
    @sup
    |> Supervisor.which_children()
    |> Enum.map(&elem(&1, 0))
  end

  # Recursive pid walk over a supervisor subtree: recurse only into
  # :supervisor-type children, collect every live pid (supervisors and
  # workers) so an ownership leak at ANY depth is caught, not just direct
  # children. :restarting/:undefined children carry no pid to compare.
  defp descendant_pids(sup) do
    sup
    |> Supervisor.which_children()
    |> Enum.flat_map(fn
      {_id, pid, :supervisor, _modules} when is_pid(pid) -> [pid | descendant_pids(pid)]
      {_id, pid, :worker, _modules} when is_pid(pid) -> [pid]
      {_id, _pid_other, _type, _modules} -> []
    end)
  end
end
