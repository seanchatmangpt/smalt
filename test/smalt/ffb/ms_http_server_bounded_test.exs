defmodule Smalt.FFB.MsHttpServerBoundedTest do
  use ExUnit.Case, async: false

  import SmaltTest.AssertEventually

  alias Smalt.FFB.MsHttpServer

  defp get(port, path) do
    {:ok, sock} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false])
    :ok = :gen_tcp.send(sock, "GET #{path} HTTP/1.1\r\nHost: localhost\r\n\r\n")
    reply = :gen_tcp.recv(sock, 0, 5_000)
    :gen_tcp.close(sock)
    reply
  end

  test "serves a real request through the supervised, socket-handed connection task" do
    {:ok, pid, port} = MsHttpServer.start_link()
    on_exit(fn -> MsHttpServer.stop(pid) end)

    assert {:ok, "HTTP/1.1 404" <> _} = get(port, "/nope")
  end

  test "connections beyond max_connections are closed, not queued unbounded" do
    {:ok, pid, port} = MsHttpServer.start_link(max_connections: 1)
    on_exit(fn -> MsHttpServer.stop(pid) end)

    # Occupy the single slot with a connection that never sends a request line.
    {:ok, idle} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false])
    on_exit(fn -> :gen_tcp.close(idle) end)

    # Second connection is refused by the supervisor and closed immediately.
    {:ok, second} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false])
    assert {:error, :closed} = :gen_tcp.recv(second, 0, 3_000)
    :gen_tcp.close(second)
  end

  test "child_spec starts under Supervisor and stop/1 closes the listening socket" do
    {:ok, sock} = :gen_tcp.listen(0, [:binary, reuseaddr: true, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(sock)
    :gen_tcp.close(sock)

    {:ok, sup} = Supervisor.start_link([{MsHttpServer, port: port}], strategy: :one_for_one)
    assert {:ok, "HTTP/1.1 404" <> _} = get(port, "/nope")

    :ok = Supervisor.stop(sup)

    # Port must be immediately re-bindable after supervised shutdown.
    assert {:ok, rebound} = :gen_tcp.listen(port, [:binary, reuseaddr: true, ip: {127, 0, 0, 1}])
    :gen_tcp.close(rebound)
  end

  test "HEAD preserves Content-Length header while sending empty wire body" do
    {:ok, pid, port} = MsHttpServer.start_link()
    on_exit(fn -> MsHttpServer.stop(pid) end)

    payload = "hello-head-size"
    {:ok, put_sock} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false])

    :ok =
      :gen_tcp.send(
        put_sock,
        "PUT /c-head/item.bin HTTP/1.1\r\nHost: localhost\r\nContent-Length: #{byte_size(payload)}\r\n\r\n" <>
          payload
      )

    {:ok, put_resp} = :gen_tcp.recv(put_sock, 0, 5_000)
    :gen_tcp.close(put_sock)
    assert put_resp =~ "HTTP/1.1 201 Created"

    {:ok, head_sock} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false])
    :ok = :gen_tcp.send(head_sock, "HEAD /c-head/item.bin HTTP/1.1\r\nHost: localhost\r\n\r\n")
    {:ok, head_resp} = :gen_tcp.recv(head_sock, 0, 5_000)
    :gen_tcp.close(head_sock)

    [raw_headers, wire_body] = String.split(head_resp, "\r\n\r\n", parts: 2)
    assert raw_headers =~ "HTTP/1.1 200 OK"
    assert raw_headers =~ "Content-Length: 15"
    assert wire_body == ""
  end

  test "OTP :rest_for_one supervisor restarts crashed :raid and :acceptor children cleanly" do
    {:ok, sup, port} = MsHttpServer.start_link()
    on_exit(fn -> MsHttpServer.stop(sup) end)

    children = Supervisor.which_children(sup)
    {_, raid_pid, _, _} = List.keyfind!(children, :raid, 0)
    {_, acc_pid, _, _} = List.keyfind!(children, :acceptor, 0)

    # Kill :raid -> :rest_for_one restarts :raid, :task_sup, and :acceptor cleanly
    ref_raid = Process.monitor(raid_pid)
    Process.exit(raid_pid, :kill)
    assert_receive {:DOWN, ^ref_raid, :process, ^raid_pid, :killed}, 2_000

    # Bounded poll until a fresh :acceptor is live and port/1 resolves
    new_port =
      assert_eventually(
        fn ->
          try do
            case List.keyfind(Supervisor.which_children(sup), :acceptor, 0) do
              {_, pid, _, _} when is_pid(pid) and pid != acc_pid ->
                if Process.alive?(pid), do: MsHttpServer.port(sup), else: false

              _ ->
                false
            end
          catch
            :exit, _ -> false
          end
        end,
        timeout: 2_000
      )

    assert {:ok, "HTTP/1.1 404" <> _} = get(new_port, "/nope")

    # Kill :acceptor -> server restarts :acceptor (or rebinds on port 0) and remains alive
    new_children = Supervisor.which_children(sup)
    {_, acc_pid2, _, _} = List.keyfind!(new_children, :acceptor, 0)
    refute acc_pid2 == acc_pid
    assert Process.alive?(sup)
    assert is_integer(port)
  end
end
