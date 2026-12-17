defmodule Smalt.Posh.PortSupervisionTest do
  use ExUnit.Case, async: false

  @bin_path Path.expand("posh/bin/posh")

  setup do
    tmp_dir = System.tmp_dir!()
    unique = Integer.to_string(:erlang.unique_integer([:positive]))
    sock_path = Path.join(tmp_dir, "posh-test-#{unique}.sock")

    on_exit(fn ->
      File.rm(sock_path)
    end)

    %{sock_path: sock_path, unique: unique}
  end

  test "supervises posh port and restarts on abnormal exit", %{
    sock_path: sock_path,
    unique: unique
  } do
    if File.exists?(@bin_path) do
      {:ok, sup} =
        Smalt.Posh.Supervisor.start_link(
          bin_path: @bin_path,
          socket_path: sock_path,
          name: :"test_posh_sup_#{unique}",
          ingress_name: :"ingress_sup_#{unique}",
          egress_name: :"egress_sup_#{unique}",
          task_supervisor_name: :"task_sup_#{unique}",
          ring_name: :"ring_#{unique}",
          log_name: :"log_#{unique}"
        )

      # Bounded poll on the real boot observable (the socket file), mirroring
      # the boot_wait pattern in lib/smalt/posh/port.ex — never a fixed sleep.
      SmaltTest.AssertEventually.assert_eventually(
        fn -> File.exists?(sock_path) end,
        timeout: 5_000
      )

      # Get the port pid
      port_pid = find_port_pid(Supervisor.which_children(sup))

      assert is_pid(port_pid)

      # Kill the port process abnormally
      Process.exit(port_pid, :kill)

      # Restart observable = a port child pid that is NOT the killed pid.
      # During async :kill delivery the OLD pid is still listed under the
      # supervisor, so an any-pid poll returns it and fakes the restart.
      # :undefined/false -> keep polling within the bounded deadline.
      new_port_pid =
        SmaltTest.AssertEventually.assert_eventually(
          fn ->
            pid = find_port_pid(Supervisor.which_children(sup))
            if is_pid(pid) and pid != port_pid, do: pid, else: false
          end,
          timeout: 5_000
        )

      # Verify supervisor restarted it
      assert is_pid(new_port_pid)
      assert new_port_pid != port_pid

      Supervisor.stop(sup)
    else
      # If binary not built yet, ensure typed error returned
      res = Smalt.Posh.Port.start_link(bin_path: "/nonexistent/posh", socket_path: sock_path)
      assert {:error, {:port, {:enoent, "/nonexistent/posh"}}} = res
    end
  end

  defp find_port_pid(children) do
    case Enum.find(children, fn
           {{Smalt.Posh.Port, _}, _pid, _, _} -> true
           {Smalt.Posh.Port, _pid, _, _} -> true
           _ -> false
         end) do
      {_id, pid, _type, _modules} when is_pid(pid) -> pid
      nil -> false
    end
  end
end
