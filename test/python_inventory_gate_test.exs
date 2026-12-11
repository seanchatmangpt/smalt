# GAP-041 — scripts/python_inventory_gate.sh courts. Real bash subprocess over
# the REAL repo runtime tree plus real scratch trees (Chicago: no doubles).
#
# Law: lib/, src/, rel/ (and mix.exs) never import or spawn Python and rel/
# bundles no *.py (python is tooling and tests only: scripts/PYTHON_INVENTORY.md).
#
# Red Witness: a planted rel/bundled.py and a planted Pythonx call in a scratch
# lib must each flip the gate from rc 0 to rc 1.
#
# Context: solo.

defmodule Smalt.PythonInventoryGateTest do
  use ExUnit.Case, async: true

  @root Path.expand("..", __DIR__)
  @gate Path.join(@root, "scripts/python_inventory_gate.sh")

  defp gate(args), do: System.cmd("bash", [@gate | args], stderr_to_stdout: true)

  defp scratch_tree do
    dir = Path.join(System.tmp_dir!(), "py-inventory-test-#{System.unique_integer([:positive])}")
    for sub <- ~w(lib rel scripts), do: File.mkdir_p!(Path.join(dir, sub))
    File.write!(Path.join(dir, "mix.exs"), "")
    File.write!(Path.join(dir, "scripts/tool.py"), "")

    on_exit(fn ->
      for sub <- ~w(lib rel scripts) do
        p = Path.join(dir, sub)
        if File.dir?(p), do: p |> File.ls!() |> Enum.each(&File.rm(Path.join(p, &1)))
        File.rmdir(p)
      end

      File.rm(Path.join(dir, "mix.exs"))
      File.rmdir(dir)
    end)

    dir
  end

  test "the real runtime tree is Python-free" do
    {out, rc} = gate([])
    assert rc == 0, out
    assert out =~ "PASS"
  end

  test "tooling .py outside rel/ is allowed (clean scratch passes)" do
    {out, rc} = gate([scratch_tree()])
    assert rc == 0, out
  end

  test "Red Witness: a *.py planted under rel/ is detected" do
    dir = scratch_tree()
    File.write!(Path.join(dir, "rel/bundled.py"), "print(1)\n")

    {out, rc} = gate([dir])
    assert rc == 1
    assert out =~ "PYTHON-BUNDLED rel/bundled.py"
  end

  test "Red Witness: a Pythonx call planted under lib/ is detected" do
    dir = scratch_tree()
    File.write!(Path.join(dir, "lib/b.ex"), "defmodule B do\n  def f, do: Pythonx.eval(\"1\", %{})\nend\n")

    {out, rc} = gate([dir])
    assert rc == 1
    assert out =~ "PYTHON-IMPORT"
  end

  test "prose mentioning the Python SDK is not an import" do
    dir = scratch_tree()
    File.write!(Path.join(dir, "lib/a.ex"), "# the Python SDK sends base64 ids\n")

    {_out, rc} = gate([dir])
    assert rc == 0
  end

  test "built-in --self-test negative control exits 0" do
    {out, rc} = gate(["--self-test"])
    assert rc == 0, out
    assert out =~ "non-vacuous"
  end
end
