defmodule Smalt.ConfidentialLedger.ServiceAudit2Test do
  @moduledoc """
  Audit-2 court for `Smalt.ConfidentialLedger.Service`: bounded tx index,
  unencodable contents do not crash the server. Real Service + JournalSink.
  """
  use ExUnit.Case, async: false

  alias Smalt.ConfidentialLedger.Service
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

    root = Path.join(System.tmp_dir!(), "journal-cla2-#{:erlang.unique_integer([:positive])}")
    dir = Path.join(root, "journal")
    File.mkdir_p!(root)
    sink = Module.concat([Cla2.Sink, Integer.to_string(:erlang.unique_integer([:positive]))])

    {:ok, _} =
      JournalSink.start_link(
        dir: dir,
        name: sink,
        segment_ceiling: 4_000,
        sync_interval_ms: 3_600_000
      )

    {:ok, _} = Service.start_link(dir: dir, sink: sink, certify_interval_ms: 0, max_txs: 3)

    on_exit(fn ->
      stop_service()

      if mount_restart == :restart do
        Supervisor.restart_child(Smalt.Plane.DataSupervisor, Smalt.ConfidentialLedger.Supervisor)
      end

      File.rm_rf!(root)
    end)

    :ok
  end

  test "unencodable contents is a typed error and the server survives" do
    pid = Process.whereis(Service)
    assert {:error, :invalid_contents} = Service.append(%{"p" => self()})
    assert Process.whereis(Service) == pid
    assert {:ok, _} = Service.append(%{"ok" => 1})
  end

  test "tx index is bounded: past max_txs append refuses and records nothing" do
    ids =
      for i <- 1..3 do
        assert {:ok, id} = Service.append(%{"i" => i})
        id
      end

    assert {:error, :ledger_degraded} = Service.append(%{"i" => 4})
    assert {:ok, %{"transactions" => txs}} = Service.transactions(nil, nil, 100)
    assert length(txs) == 3
    assert Enum.map(txs, & &1["transactionId"]) == ids
  end

  test "certify with a real sealed segment commits and a call returns :ok" do
    {:ok, id} = Service.append(%{"c" => 1})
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
