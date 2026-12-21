defmodule Smalt.Aoq.Replication.ReplicatorTest do
  use ExUnit.Case, async: false

  alias Smalt.Aoq.Frame
  alias Smalt.Aoq.Replication.Replicator
  alias Smalt.Aoq.Tables

  setup do
    :ok = Tables.boot()
    dir = Path.join(System.tmp_dir!(), "smalt_w01_#{:erlang.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    {:ok, state_path: Path.join(dir, "replicator.state")}
  end

  test "persists monotonic (lease_epoch, frame_seq) across cold restarts", %{
    state_path: state_path
  } do
    source_id = "s21.src.w01"

    assert {:ok, {0, 0}} = Replicator.load_state(state_path)

    # First run
    assert {:ok, s1} = Replicator.build_stream(["entry-1", "entry-2"], source_id, state_path: state_path)
    assert s1.lease_epoch == 1
    assert s1.last_seq == 2
    assert length(s1.frames) == 2

    [f1, f2] = Enum.map(s1.frames, &IO.iodata_to_binary/1)
    assert {:ok, {%Frame{key_id: 1, seq: 1, frame_ordinal: 1}, _}} = Frame.decode(f1)
    assert {:ok, {%Frame{key_id: 1, seq: 2, frame_ordinal: 2}, _}} = Frame.decode(f2)

    assert {:ok, {1, 2}} = Replicator.load_state(state_path)

    # Simulated cold restart: new call reading only the persisted state file
    assert {:ok, s2} = Replicator.build_stream(["entry-3"], source_id, state_path: state_path)
    assert s2.lease_epoch == 2
    assert s2.last_seq == 3

    [f3] = Enum.map(s2.frames, &IO.iodata_to_binary/1)
    assert {:ok, {%Frame{key_id: 2, seq: 3, frame_ordinal: 3}, _}} = Frame.decode(f3)

    assert {:ok, {2, 3}} = Replicator.load_state(state_path)
  end

  test "refuses duplicate or regressed (lease_epoch, frame_seq) with 0xE104", %{
    state_path: state_path
  } do
    source_id = "s21.src.w01-replay"

    assert {:ok, s1} =
             Replicator.build_stream(["alpha", "beta"], source_id,
               state_path: state_path,
               lease_epoch: 5,
               start_seq: 10
             )

    assert s1.lease_epoch == 5
    assert s1.last_seq == 11

    # Duplicate exact (lease_epoch, frame_seq)
    assert {:error, {0xE104, :duplicate_sequence}} =
             Replicator.build_stream(["gamma"], source_id,
               state_path: state_path,
               lease_epoch: 5,
               start_seq: 11
             )

    # Regressed epoch
    assert {:error, {0xE104, :duplicate_sequence}} =
             Replicator.build_stream(["gamma"], source_id,
               state_path: state_path,
               lease_epoch: 4,
               start_seq: 99
             )

    # Regressed seq in same epoch
    assert {:error, {0xE104, :duplicate_sequence}} =
             Replicator.build_stream(["gamma"], source_id,
               state_path: state_path,
               lease_epoch: 5,
               start_seq: 10
             )

    # Strictly greater seq in same epoch succeeds
    assert {:ok, s2} =
             Replicator.build_stream(["gamma"], source_id,
               state_path: state_path,
               lease_epoch: 5,
               start_seq: 12
             )

    assert s2.lease_epoch == 5
    assert s2.last_seq == 12
  end
end
