defmodule Smalt.ConfidentialLedger.RouterAudit3Test do
  @moduledoc """
  Audit-3 court for the Confidential Ledger router and `Service.certify/0`.
  Real Plug.Test conns against the real Router, real Service, real JournalSink.
  """
  use ExUnit.Case, async: false
  import Plug.Test
  import Plug.Conn

  alias Smalt.ConfidentialLedger.{Router, Service}
  alias Smalt.Storage.JournalSink

  setup do
    mount_restart =
      case Supervisor.terminate_child(
             Smalt.Plane.DataSupervisor,
             Smalt.ConfidentialLedger.Supervisor
           ) do
        :ok -> :restart
        {:error, _} -> :noop
      end

    stop_service()

    root = Path.join(System.tmp_dir!(), "journal-clr3-#{:erlang.unique_integer([:positive])}")
    dir = Path.join(root, "journal")
    File.mkdir_p!(root)
    sink = Module.concat([Clr3.Sink, Integer.to_string(:erlang.unique_integer([:positive]))])

    {:ok, _} =
      JournalSink.start_link(
        dir: dir,
        name: sink,
        segment_ceiling: 4_000,
        sync_interval_ms: 3_600_000
      )

    {:ok, _} = Service.start_link(dir: dir, sink: sink, certify_interval_ms: 0)

    on_exit(fn ->
      stop_service()

      if mount_restart == :restart do
        Supervisor.restart_child(Smalt.Plane.DataSupervisor, Smalt.ConfidentialLedger.Supervisor)
      end

      File.rm_rf!(root)
    end)

    %{dir: dir, sink: sink}
  end

  defp call(method, path, body \\ nil) do
    conn(method, path, body)
    |> put_req_header("content-type", "application/json")
    |> Router.call(Router.init([]))
  end

  test "valid append answers 201 with a transactionId" do
    conn = call(:post, "/app/transactions", Jason.encode!(%{"contents" => %{"a" => 1}}))
    assert conn.status == 201
    assert %{"transactionId" => id} = Jason.decode!(conn.resp_body)
    assert is_binary(id)
  end

  test "malformed body answers 400 InvalidBody, never a 500" do
    conn = call(:post, "/app/transactions", "[1,2]")
    assert conn.status == 400
    assert %{"error" => %{"code" => "InvalidBody"}} = Jason.decode!(conn.resp_body)
  end

  test "unknown tx id answers a typed 404 body with no inspect leak" do
    conn = call(:get, "/app/transactions/999.1")
    assert conn.status == 404
    assert %{"error" => %{"code" => "TransactionNotFound"}} = Jason.decode!(conn.resp_body)
    refute conn.resp_body =~ "{:error"
  end

  test "certify returns a typed error when a sealed segment is refused", %{dir: dir, sink: sink} do
    big = String.duplicate("x", 3_000)
    assert {:ok, _} = Service.append(%{"p" => big})
    assert {:ok, _} = Service.append(%{"p" => big})
    _ = JournalSink.seal(sink)

    assert {:ok, [_ | _] = segs} = Smalt.Storage.JournalReader.discover_sealed_segments(dir)
    # A deleted meta is quarantined by discovery (SPOF-A3) and never reaches
    # certify; a corrupt meta stays discoverable and must refuse typed.
    Enum.each(segs, fn seg -> File.write!(seg <> ".meta.json", "not json") end)

    assert {:error, {:segments_refused, n}} = Service.certify()
    assert n >= 1
  end

  test "certify over a healthy sealed segment still returns :ok" do
    assert {:ok, id} = Service.append(%{"c" => 1})
    assert :ok = Service.certify()
    assert {:ok, %{"state" => "Committed"}} = Service.transaction(id)
  end

  defp stop_service do
    case Process.whereis(Service) do
      nil ->
        :ok

      pid ->
        ref = Process.monitor(pid)

        try do
          GenServer.stop(pid)
        catch
          :exit, _ -> :ok
        end

        receive do
          {:DOWN, ^ref, _, _, _} -> :ok
        after
          5_000 -> flunk("Service did not stop")
        end
    end
  end
end
