defmodule Smalt.Messaging.PartitionLogRetentionTest do
  # Real PartitionLog + real JournalSink on a tmp dir, private ETS tables.
  # Context: solo. async: false (Application env is global).
  use ExUnit.Case, async: false

  alias Smalt.Messaging.PartitionLog

  @topic "retention-topic"

  setup do
    uniq = Integer.to_string(System.unique_integer([:positive]))
    dir = Path.join(System.tmp_dir!(), "pl-retention-" <> uniq)
    File.mkdir_p!(dir)

    sink = String.to_atom("pl_ret_sink_" <> uniq)
    server = String.to_atom("pl_ret_server_" <> uniq)
    batches = String.to_atom("pl_ret_batches_" <> uniq)
    next = String.to_atom("pl_ret_next_" <> uniq)

    prev = Application.fetch_env(:smalt, :partition_log_max_batches)
    Application.put_env(:smalt, :partition_log_max_batches, 5)

    on_exit(fn ->
      case prev do
        {:ok, v} -> Application.put_env(:smalt, :partition_log_max_batches, v)
        :error -> Application.delete_env(:smalt, :partition_log_max_batches)
      end

      File.rm_rf!(dir)
    end)

    start_supervised!(
      {Smalt.Storage.JournalSink, dir: dir, name: sink, segment_ceiling: 8 * 1024 * 1024}
    )

    start_supervised!(%{
      id: server,
      start:
        {PartitionLog, :start_link,
         [
           [
             name: server,
             dir: dir,
             sink: sink,
             tables: [batches: batches, next: next],
             parser: {Smalt.Aoq.Storage, :passthrough_parser, []},
             fan_out: nil,
             guard: nil,
             event_type: 0x414F
           ]
         ]}
    })

    %{server: server, tables: [batches: batches, next: next], batches: batches}
  end

  defp produce(server, n) do
    for i <- 0..(n - 1) do
      assert {:ok, ^i, 1} = PartitionLog.produce(server, @topic, 0, ["row-#{i}"], 0x414F)
    end
  end

  test "below the cap nothing is trimmed", %{server: server, tables: tables} do
    produce(server, 5)
    assert PartitionLog.high_watermark(tables, @topic, 0) == 5
    assert tables |> PartitionLog.fetch(@topic, 0, 0) |> Enum.map(& &1.base_offset) == [0, 1, 2, 3, 4]
  end

  test "over the cap trims oldest batches, hwm unchanged, trimmed fetch is typed-safe",
       %{server: server, tables: tables, batches: batches} do
    produce(server, 12)

    assert PartitionLog.high_watermark(tables, @topic, 0) == 12
    assert :ets.info(batches, :size) == 5

    bases = tables |> PartitionLog.fetch(@topic, 0, 0) |> Enum.map(& &1.base_offset)
    assert bases == [7, 8, 9, 10, 11]

    # fetching a trimmed offset returns survivors, no crash
    assert tables |> PartitionLog.fetch(@topic, 0, 2) |> Enum.map(& &1.base_offset) == bases

    # producing continues at the monotonic hwm
    assert {:ok, 12, 1} = PartitionLog.produce(server, @topic, 0, ["row-12"], 0x414F)
    assert PartitionLog.high_watermark(tables, @topic, 0) == 13
  end

  test "an under-cap partition is never trimmed while another partition is over cap",
       %{server: server, tables: tables} do
    produce(server, 8)

    for i <- 0..1 do
      assert {:ok, ^i, 1} = PartitionLog.produce(server, @topic, 1, ["small-#{i}"], 0x414F)
    end

    assert tables |> PartitionLog.fetch(@topic, 1, 0) |> Enum.map(& &1.base_offset) == [0, 1]
    assert tables |> PartitionLog.fetch(@topic, 0, 0) |> Enum.map(& &1.base_offset) == [3, 4, 5, 6, 7]
    assert PartitionLog.high_watermark(tables, @topic, 0) == 8
    assert PartitionLog.high_watermark(tables, @topic, 1) == 2
  end

  test "invalid cap values fall back to the default" do
    Application.put_env(:smalt, :partition_log_max_batches, 0)
    assert PartitionLog.max_batches() == 1_000_000
    Application.put_env(:smalt, :partition_log_max_batches, :nope)
    assert PartitionLog.max_batches() == 1_000_000
  end
end
