defmodule Smalt.PoshAllowlistScriptTest do
  use ExUnit.Case, async: true

  @moduletag :scripts
  @root Path.expand("../..", __DIR__)
  @merge Path.join(@root, "scripts/posh_merge_allowlist.sh")
  @freeze Path.join(@root, "scripts/test_freeze_gate.sh")

  setup do
    dir = Path.join(System.tmp_dir!(), "posh_allow_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  defp merge(dir, fragment, config) do
    f = Path.join(dir, "frag.yaml")
    c = Path.join(dir, "posh.yaml")
    File.write!(f, fragment)
    File.write!(c, config)
    System.cmd("bash", [@merge, "--fragment", f, "--config", c], stderr_to_stdout: true)
  end

  @two_hosts "egress_allowlist:\n- a.example.com\n- b.example.com\n"

  test "two-host fragment: subset config passes", %{dir: dir} do
    {out, rc} = merge(dir, @two_hosts, "egress_allowlist:\n  - a.example.com\n  - b.example.com\n")
    assert rc == 0, out
    assert out =~ "PASS"
    assert out =~ "2 graph-projected hosts"
  end

  test "widening entry fails with exit 1", %{dir: dir} do
    {out, rc} = merge(dir, @two_hosts, "egress_allowlist:\n  - a.example.com\n  - evil.example.org\n")
    assert rc == 1
    assert out =~ "evil.example.org"
  end

  test "multi-host fragment does not concatenate hosts", %{dir: dir} do
    {out, rc} = merge(dir, @two_hosts, "egress_allowlist:\n  - a.example.comb.example.com\n")
    assert rc == 1, out
  end

  test "zero-entry fragment with empty allowlist refuses with exit 3", %{dir: dir} do
    {out, rc} = merge(dir, "egress_allowlist: []\n", "egress_allowlist: []\n")
    assert rc == 3
    assert out =~ "zero host entries"
    # The refusal message itself says "refusing vacuous PASS"; refute only a PASS verdict line.
    refute out =~ ~r/^\s*(\[[^\]]*\]\s*)?PASS\b/m
  end

  describe "test_freeze_gate.sh --json" do
    defp git!(dir, args) do
      env = [
        {"GIT_AUTHOR_NAME", "t"},
        {"GIT_AUTHOR_EMAIL", "t@example.com"},
        {"GIT_COMMITTER_NAME", "t"},
        {"GIT_COMMITTER_EMAIL", "t@example.com"}
      ]

      {out, 0} = System.cmd("git", args, cd: dir, env: env, stderr_to_stdout: true)
      out
    end

    defp freeze(dir, fix_mode) do
      env = [{"SMALT_FIX_MODE", fix_mode}]
      System.cmd("bash", [@freeze, "--json"], cd: dir, env: env, stderr_to_stdout: true)
    end

    test "exits nonzero on violation, zero when clean", %{dir: dir} do
      git!(dir, ["init", "-q"])
      File.write!(Path.join(dir, "README"), "x\n")
      git!(dir, ["add", "README"])
      git!(dir, ["commit", "-q", "-m", "init"])

      {out, rc} = freeze(dir, "1")
      assert rc == 0, out
      assert out =~ ~s("violations": 0)

      File.mkdir_p!(Path.join(dir, "test/internal"))
      File.write!(Path.join(dir, "test/internal/new_test.exs"), "# new\n")

      {out, rc} = freeze(dir, "1")
      assert rc == 1, out
      assert out =~ ~s("violations": 1)

      {_out, rc} = freeze(dir, "")
      assert rc == 0
    end
  end
end
