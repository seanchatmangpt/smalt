Code.require_file("raid_wire_server.exs", __DIR__)

defmodule Smalt.Raid.SpotMdsAuditTest do
  use ExUnit.Case, async: false

  alias Smalt.Raid.{MdsStore, SpotWriter}
  alias Smalt.Raid.Test.Fleet

  @moduletag timeout: 60_000

  test "partition_code/0 is the typed 0xE50A refusal code" do
    assert MdsStore.partition_code() == 0xE50A
  end

  test "an unreachable IMDS endpoint reads as no preempt notice and the writer survives" do
    root = Fleet.tmp_root("spot-mds-audit")
    fleet = Fleet.start(root)

    on_exit(fn ->
      Fleet.stop_all(fleet)
      File.rm_rf(root)
    end)

    # Port 1 refuses connections: the probe must resolve to "not preempted".
    imds = %{aws: "http://127.0.0.1:1", azure: "http://127.0.0.1:1"}

    {:ok, writer} =
      SpotWriter.start_link(backend_opts: [endpoints: fleet.endpoints], imds: imds, poll_ms: 10)

    payload = :binary.copy("audit", 64)
    assert {:ok, :written} = SpotWriter.write(writer, "audit-tx", payload)
    assert {:ok, ^payload} = SpotWriter.read(writer, "audit-tx")
    assert {:ok, :duplicate} = SpotWriter.write(writer, "audit-tx", payload)
    assert {:error, :txid_conflict} = SpotWriter.write(writer, "audit-tx", "other")

    status = SpotWriter.status(writer)
    assert status.down == []
    assert status.abandoned == 0
    assert Process.alive?(writer)
  end
end
