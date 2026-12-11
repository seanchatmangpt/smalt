# GAP-041 — scripts/root_clutter_gate.sh courts. Real bash subprocess against
# real scratch directories (Chicago: no doubles). The gate is detect-only; the
# repo's own root currently carries clutter (erl_crash.dump, *.beam), so these
# courts deliberately do NOT assert the live root is clean — that is the gate's
# job at `just` time, and cleaning it is an operator-approved deletion.
#
# Red Witness: a planted erl_crash.dump / *.beam in a scratch dir must flip the
# gate from rc 0 to rc 1 (clean control -> planted -> detected).
#
# Context: solo.

defmodule Smalt.RootClutterGateTest do
  use ExUnit.Case, async: true

  @gate Path.expand("../scripts/root_clutter_gate.sh", __DIR__)

  defp gate(args), do: System.cmd("bash", [@gate | args], stderr_to_stdout: true)

  defp scratch do
    dir = Path.join(System.tmp_dir!(), "root-clutter-test-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    on_exit(fn ->
      dir |> File.ls!() |> Enum.each(&File.rm(Path.join(dir, &1)))
      File.rmdir(dir)
    end)

    dir
  end

  test "gate script exists" do
    assert File.regular?(@gate)
  end

  test "clean scratch root passes" do
    {out, rc} = gate([scratch()])
    assert rc == 0, out
    assert out =~ "PASS"
  end

  test "Red Witness: planted erl_crash.dump is detected (rc 1), file untouched" do
    dir = scratch()
    dump = Path.join(dir, "erl_crash.dump")
    File.write!(dump, "x")

    {out, rc} = gate([dir])
    assert rc == 1
    assert out =~ "CLUTTER erl_crash.dump"
    assert File.exists?(dump), "detect-only: the gate must never delete"
  end

  test "Red Witness: planted root *.beam is detected (rc 1)" do
    dir = scratch()
    File.write!(Path.join(dir, "probe.beam"), "x")

    {out, rc} = gate([dir])
    assert rc == 1
    assert out =~ "CLUTTER probe.beam"
  end

  test "a nested *.beam (not root-level) is not clutter" do
    dir = scratch()
    nested = Path.join(dir, "ebin")
    File.mkdir_p!(nested)
    File.write!(Path.join(nested, "ok.beam"), "x")

    on_exit(fn ->
      File.rm(Path.join(nested, "ok.beam"))
      File.rmdir(nested)
    end)

    {_out, rc} = gate([dir])
    assert rc == 0
  end

  test "built-in --self-test negative control exits 0" do
    {out, rc} = gate(["--self-test"])
    assert rc == 0, out
    assert out =~ "non-vacuous"
  end
end
