defmodule Smalt.ConfidentialLedger.RouterHardeningTest do
  @moduledoc """
  Hardening court for `Smalt.ConfidentialLedger.Router` and
  `Smalt.HTTP.CappedBody`: JSON error envelope on crash, 1 MiB body cap,
  cumulative read deadline. Real Plug.Test conns, real Service + JournalSink.
  """
  use ExUnit.Case, async: false
  import Plug.Test

  alias Smalt.ConfidentialLedger.{Router, Service}
  alias Smalt.HTTP.CappedBody
  alias Smalt.Storage.JournalSink

  @opts Router.init([])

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

    root =
      Path.join(System.tmp_dir!(), "journal-clrh-#{:erlang.unique_integer([:positive])}")

    dir = Path.join(root, "journal")
    File.mkdir_p!(root)
    sink = Module.concat([ClRh.Sink, Integer.to_string(:erlang.unique_integer([:positive]))])

    {:ok, _} =
      JournalSink.start_link(
        dir: dir,
        name: sink,
        segment_ceiling: 4_000,
        sync_interval_ms: 3_600_000
      )

    {:ok, _} = Service.start_link(dir: dir, sink: sink, certify_interval_ms: 40)

    on_exit(fn ->
      stop_service()

      if mount_restart == :restart do
        Supervisor.restart_child(
          Smalt.Plane.DataSupervisor,
          Smalt.ConfidentialLedger.Supervisor
        )
      end

      File.rm_rf!(root)
    end)

    :ok
  end

  test "body over 1 MiB is refused 413 BodyTooLarge" do
    big = String.duplicate("a", 1_048_577)
    conn = Router.call(conn(:post, "/app/transactions", big), @opts)
    assert conn.status == 413
    assert %{"error" => %{"code" => "BodyTooLarge"}} = Jason.decode!(conn.resp_body)
  end

  test "small entry is admitted 201 and /latest returns it" do
    conn =
      conn(:post, "/app/transactions", Jason.encode!(%{"contents" => %{"k" => 1}}))
      |> Router.call(@opts)

    assert conn.status == 201
    %{"transactionId" => id} = Jason.decode!(conn.resp_body)

    latest = Router.call(conn(:get, "/app/transactions/latest"), @opts)
    assert latest.status == 200
    assert %{"entry" => %{"transactionId" => ^id}} = Jason.decode!(latest.resp_body)
  end

  test "crash inside a handler renders the JSON 500 envelope before re-raising" do
    # Service stopped: GenServer.call exits :noproc inside the route.
    stop_service()
    conn = conn(:get, "/app/transactions/latest")
    {Plug.Adapters.Test.Conn, %{ref: ref}} = conn.adapter

    caught =
      try do
        Router.call(conn, @opts)
        :no_crash
      catch
        kind, _reason -> kind
      end

    assert caught == :exit
    assert_received {^ref, {500, headers, body}}
    assert %{"error" => %{"code" => "InternalServerError"}} = Jason.decode!(body)
    assert {"content-type", "application/json" <> _} = List.keyfind(headers, "content-type", 0)
    assert List.keyfind(headers, "x-ms-request-id", 0)
  end

  test "CappedBody exhausted deadline returns typed timeout" do
    conn = conn(:post, "/", "hello")
    assert {:error, :timeout, _} = CappedBody.read(conn, 100, deadline_ms: 0)
  end

  test "CappedBody within deadline still reads" do
    conn = conn(:post, "/", "hello")
    assert {:ok, "hello", _} = CappedBody.read(conn, 100, deadline_ms: 30_000)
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
