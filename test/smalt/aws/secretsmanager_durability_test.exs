defmodule Smalt.AWS.SecretsManagerDurabilityTest do
  use ExUnit.Case, async: false

  alias Smalt.AWS.SecretsManager, as: SM

  setup do
    dir = Path.join(System.tmp_dir!(), "sm_dur_#{System.unique_integer([:positive])}_#{:erlang.phash2(make_ref())}")
    on_exit(fn -> File.rm_rf!(dir) end)
    name = :"sm_dur_#{System.unique_integer([:positive])}"
    start_supervised!({SM, name: name, dir: dir})
    {:ok, name: name}
  end

  defp await_restart(name, old, deadline) do
    case Process.whereis(name) do
      pid when is_pid(pid) and pid != old ->
        pid

      _ ->
        if System.monotonic_time(:millisecond) > deadline, do: flunk("owner not restarted")
        receive do
        after
          2 -> await_restart(name, old, deadline)
        end
    end
  end

  test "secret survives owner kill + supervised restart", %{name: name} do
    assert {:ok, %{"VersionId" => vid}} =
             SM.call(name, :create, ["us-east-1", %{"Name" => "dur/s1", "SecretString" => "hunter2"}])

    old = Process.whereis(name)
    ref = Process.monitor(old)
    Process.exit(old, :kill)
    assert_receive {:DOWN, ^ref, :process, ^old, :killed}, 2_000

    new = await_restart(name, old, System.monotonic_time(:millisecond) + 5_000)
    assert new != old

    assert {:ok, got} = SM.call(name, :get_value, [%{"SecretId" => "dur/s1"}])
    assert got["SecretString"] == "hunter2"
    assert got["VersionId"] == vid
  end

  test "call/3 refuses non-op function names" do
    assert_raise FunctionClauseError, fn -> SM.call(self(), :fetch, [%{}]) end
  end
end
