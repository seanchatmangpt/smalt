defmodule Smalt.PartitionLogIndexTest.CountParser do
  @moduledoc "Hand-written real parser: payload `batch:<digit>:...` carries <digit> records."
  @spec parse(binary()) :: {:ok, pos_integer(), [binary()]}
  def parse(<<"batch:", k, _::binary>> = raw) when k in ?1..?9, do: {:ok, k - ?0, [raw]}
end

defmodule Smalt.PartitionLogIndexTest do
  # Real PartitionLog + real JournalSink (real seal) on a tmp dir. Context: solo.
  # async: false (Application env is global). No sleeps.
  use ExUnit.Case, async: false

  alias Smalt.Messaging.PartitionLog
  alias Smalt.Storage.JournalSink

  @topic "idx-topic"
  @et 0x414F

  setup do
    uniq = Integer.to_string(System.unique_integer([:positive]))
    dir = Path.join(System.tmp_dir!(), "pl-index-" <> uniq)
    File.mkdir_p!(dir)

    sink = String.to_atom("pl_idx_sink_" <> uniq)
    server = String.to_atom("pl_idx_server_" <> uniq)
    batches = String.to_atom("pl_idx_batches_" <> uniq)
    next = String.to_atom("pl_idx_next_" <> uniq)
    tables = [batches: batches, next: next]

    prev = Application.fetch_env(:smalt, :partition_log_max_batches)
    Application.put_env(:smalt, :partition_log_max_batches, 3)

    on_exit(fn ->
      case prev do
        {:ok, v} -> Application.put_env(:smalt, :partition_log_max_batches, v)
        :error -> Application.delete_env(:smalt, :partition_log_max_batches)
      end

      File.rm_rf!(dir)
    end)

    start_supervised!(
      {JournalSink, dir: dir, name: sink, segment_ceiling: 8 * 1024 * 1024}
    )

    spec = %{
      id: server,
      start:
        {PartitionLog, :start_link,
         [
           [
             name: server,
             dir: dir,
             sink: sink,
             tables: tables,
             parser: {Smalt.Aoq.Storage, :passthrough_parser, []},
             fan_out: nil,
             guard: nil,
             event_type: @et
           ]
         ]}
    }

    start_supervised!(spec)
    %{server: server, sink: sink, tables: tables, spec: spec}
  end

  defp produce(server, from, to) do
    for i <- from..to do
      assert {:ok, ^i, 1} = PartitionLog.produce(server, @topic, 0, ["row-#{i}"], @et)
    end
  end

  defp bases(tables, off), do: tables |> PartitionLog.fetch(@topic, 0, off) |> Enum.map(& &1.base_offset)

  test "replay_sealed rebuilds index; fetch consistent", %{server: server, sink: sink, tables: tables} do
    produce(server, 0, 2)
    assert %{} = JournalSink.seal(sink)

    # Drop the in-memory projection, then replay from the sealed journal.
    :ets.delete_all_objects(tables[:batches])
    :ets.delete_all_objects(tables[:next])
    assert 3 = GenServer.call(server, :replay_sealed)

    assert bases(tables, 0) == [0, 1, 2]
    assert bases(tables, 2) == [2]
    assert {:ok, [_, _, _]} = PartitionLog.fetch_checked(tables, @topic, 0, 0)

    # Subsequent produce continues from the replayed hwm and the index tracks it.
    assert {:ok, 3, 1} = PartitionLog.produce(server, @topic, 0, ["row-3"], @et)
    assert bases(tables, 0) == [1, 2, 3]
  end

  test "restart over same dir keeps the retention cap", %{
    server: server,
    sink: sink,
    tables: tables,
    spec: spec
  } do
    produce(server, 0, 5)
    assert bases(tables, 0) == [3, 4, 5]
    assert %{} = JournalSink.seal(sink)

    :ok = stop_supervised(server)
    start_supervised!(spec)

    # Journal replays all 6 frames; reconcile re-trims to the cap.
    assert bases(tables, 0) == [3, 4, 5]
    assert PartitionLog.high_watermark(tables, @topic, 0) == 6
    assert {:error, :offset_trimmed, 3} = PartitionLog.fetch_checked(tables, @topic, 0, 0)
  end

  # Index vs batches vs counters vs next must agree (the derived-state law).
  defp assert_consistent(tables) do
    batches = tables[:batches]
    idx = PartitionLog.index_table(batches)

    keys = :ets.select(batches, [{{{:"$1", :"$2", :"$3"}, :_}, [], [{{:"$1", :"$2", :"$3"}}]}])
    idx_keys = :ets.select(idx, [{{{:"$1", :"$2", :"$3"}}, [], [{{:"$1", :"$2", :"$3"}}]}])
    assert Enum.sort(keys) == Enum.sort(idx_keys)

    counts = Enum.frequencies_by(keys, fn {t, q, _} -> {t, q} end)

    counters =
      :ets.select(idx, [{{{:count, :"$1", :"$2"}, :"$3"}, [], [{{{{:"$1", :"$2"}}, :"$3"}}]}])
      |> Map.new()

    assert counts == counters

    for {{t, q}, _} <- counts do
      max_end =
        for {^t, ^q, b} <- keys, do: b + elem(hd(:ets.lookup(batches, {t, q, b})), 1).count

      assert PartitionLog.high_watermark(tables, t, q) >= Enum.max(max_end)
    end
  end

  test "multiple topics and partitions stay isolated and consistent", %{
    server: server,
    tables: tables
  } do
    for {t, q} <- [{"ta", 0}, {"ta", 1}, {"tb", 0}], i <- 0..1 do
      assert {:ok, ^i, 1} = PartitionLog.produce(server, t, q, ["#{t}-#{q}-#{i}"], @et)
    end

    for {t, q} <- [{"ta", 0}, {"ta", 1}, {"tb", 0}] do
      assert [0, 1] == tables |> PartitionLog.fetch(t, q, 0) |> Enum.map(& &1.base_offset)
      assert [1] == tables |> PartitionLog.fetch(t, q, 1) |> Enum.map(& &1.base_offset)
      assert PartitionLog.high_watermark(tables, t, q) == 2

      assert ["#{t}-#{q}-0", "#{t}-#{q}-1"] ==
               tables |> PartitionLog.fetch(t, q, 0) |> Enum.map(& &1.raw)
    end

    assert [] == PartitionLog.fetch(tables, "tc", 0, 0)
    assert_consistent(tables)
  end

  test "trim in one partition does not mark another partition trimmed", %{
    server: server,
    tables: tables
  } do
    produce(server, 0, 4)
    assert {:ok, 0, 1} = PartitionLog.produce(server, @topic, 1, ["other"], @et)

    assert {:error, :offset_trimmed, 2} = PartitionLog.fetch_checked(tables, @topic, 0, 0)
    assert {:ok, [%{base_offset: 0}]} = PartitionLog.fetch_checked(tables, @topic, 1, 0)
    assert_consistent(tables)
  end

  test "replay_sealed twice over an intact table is idempotent", %{
    server: server,
    sink: sink,
    tables: tables
  } do
    produce(server, 0, 2)
    assert %{} = JournalSink.seal(sink)

    # n counts frames actually inserted: the first pass restores nothing new
    # over an intact table, and neither does the second.
    assert 0 = GenServer.call(server, :replay_sealed)
    assert 0 = GenServer.call(server, :replay_sealed)

    assert bases(tables, 0) == [0, 1, 2]
    assert :ets.info(tables[:batches], :size) == 3
    assert PartitionLog.high_watermark(tables, @topic, 0) == 3
    assert_consistent(tables)
  end

  test "replay on a live table does not resurrect trimmed frames; n counts inserts", %{
    server: server,
    sink: sink,
    tables: tables
  } do
    produce(server, 0, 4)
    assert bases(tables, 0) == [2, 3, 4]
    assert %{} = JournalSink.seal(sink)

    # Lose one retained row; the journal still holds all five frames.
    :ets.delete(tables[:batches], {@topic, 0, 4})

    assert 1 = GenServer.call(server, :replay_sealed)

    assert bases(tables, 0) == [2, 3, 4]
    assert :ets.info(tables[:batches], :size) == 3
    assert {:error, :offset_trimmed, 2} = PartitionLog.fetch_checked(tables, @topic, 0, 0)
    assert PartitionLog.high_watermark(tables, @topic, 0) == 5
    assert_consistent(tables)
  end

  test "short-lived process that calls ensure_tables first cannot take the server down" do
    uniq = Integer.to_string(System.unique_integer([:positive]))
    dir = Path.join(System.tmp_dir!(), "pl-owner-" <> uniq)
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    sink = String.to_atom("pl_own_sink_" <> uniq)
    server = String.to_atom("pl_own_server_" <> uniq)
    tables = [batches: String.to_atom("pl_own_b_" <> uniq), next: String.to_atom("pl_own_n_" <> uniq)]

    start_supervised!(
      Supervisor.child_spec({JournalSink, dir: dir, name: sink, segment_ceiling: 8 * 1024 * 1024},
        id: sink
      )
    )

    {pid, ref} = spawn_monitor(fn -> :ok = PartitionLog.ensure_tables(tables) end)
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 5_000

    # Creator is gone; the tables must have survived it.
    assert :ets.info(tables[:batches]) != :undefined
    assert :ets.info(tables[:next]) != :undefined

    start_supervised!(%{
      id: server,
      start:
        {PartitionLog, :start_link,
         [
           [
             name: server,
             dir: dir,
             sink: sink,
             tables: tables,
             parser: {Smalt.Aoq.Storage, :passthrough_parser, []},
             fan_out: nil,
             guard: nil,
             event_type: @et
           ]
         ]}
    })

    assert {:ok, 0, 1} = PartitionLog.produce(server, @topic, 0, ["a"], @et)
    assert {:ok, 1, 1} = PartitionLog.produce(server, @topic, 0, ["b"], @et)
    assert bases(tables, 0) == [0, 1]
    assert :ets.info(PartitionLog.index_table(tables[:batches]), :owner) == Process.whereis(server)
  end

  test "reader that calls ensure_tables after the server started then exits is harmless", %{
    server: server,
    tables: tables
  } do
    {pid, ref} = spawn_monitor(fn -> :ok = PartitionLog.ensure_tables(tables) end)
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 5_000

    assert {:ok, 0, 1} = PartitionLog.produce(server, @topic, 0, ["x"], @et)
    assert bases(tables, 0) == [0]
  end

  test "ownership_status classifies owned / heir_protected / foreign_no_heir / absent" do
    uniq = Integer.to_string(System.unique_integer([:positive]))

    # owned: created by this process.
    own = :pl_os_own_t
    :ets.new(:pl_os_own_t, [:named_table, :public])
    on_exit(fn -> if :ets.whereis(:pl_os_own_t) != :undefined, do: :ets.delete(:pl_os_own_t) end)
    assert :owned = PartitionLog.ownership_status(own)

    # heir_protected: created by a reader that exited; :init inherited it.
    tables = [batches: String.to_atom("pl_os_b_" <> uniq), next: String.to_atom("pl_os_n_" <> uniq)]
    {pid, ref} = spawn_monitor(fn -> :ok = PartitionLog.ensure_tables(tables) end)
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 5_000
    assert :heir_protected = PartitionLog.ownership_status(tables[:batches])

    # foreign_no_heir: live other process, no heir.
    foreign = :pl_os_foreign_t
    on_exit(fn -> if :ets.whereis(:pl_os_foreign_t) != :undefined, do: :ets.delete(:pl_os_foreign_t) end)
    parent = self()

    {fpid, fref} =
      spawn_monitor(fn ->
        :ets.new(:pl_os_foreign_t, [:named_table, :public])
        send(parent, :created)

        receive do
          :stop -> :ok
        end
      end)

    assert_receive :created, 5_000
    assert :foreign_no_heir = PartitionLog.ownership_status(foreign)
    send(fpid, :stop)
    assert_receive {:DOWN, ^fref, :process, ^fpid, :normal}, 5_000

    assert :absent = PartitionLog.ownership_status(foreign)
  end

  test "table_ownership reports the running server's tables", %{
    server: server,
    tables: tables
  } do
    own = PartitionLog.table_ownership(tables, server)
    idx = PartitionLog.index_table(tables[:batches])
    assert %{^idx => :owned} = own
    assert own[tables[:batches]] == :owned
    assert own[tables[:next]] == :owned
  end

  test "restart over a reader-created (init-owned) table leaves the index consistent" do
    uniq = Integer.to_string(System.unique_integer([:positive]))
    dir = Path.join(System.tmp_dir!(), "pl-restart-" <> uniq)
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    sink = String.to_atom("pl_rs_sink_" <> uniq)
    server = String.to_atom("pl_rs_server_" <> uniq)
    tables = [batches: String.to_atom("pl_rs_b_" <> uniq), next: String.to_atom("pl_rs_n_" <> uniq)]

    start_supervised!(
      Supervisor.child_spec({JournalSink, dir: dir, name: sink, segment_ceiling: 8 * 1024 * 1024},
        id: sink
      )
    )

    {pid, ref} = spawn_monitor(fn -> :ok = PartitionLog.ensure_tables(tables) end)
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 5_000
    assert :heir_protected = PartitionLog.ownership_status(tables[:batches])

    spec = %{
      id: server,
      start:
        {PartitionLog, :start_link,
         [
           [
             name: server,
             dir: dir,
             sink: sink,
             tables: tables,
             parser: {Smalt.Aoq.Storage, :passthrough_parser, []},
             fan_out: nil,
             guard: nil,
             event_type: @et
           ]
         ]}
    }

    start_supervised!(spec)
    produce(server, 0, 1)
    assert_consistent(tables)

    # Server dies; the init-owned batches survive, the server-owned index does not.
    :ok = stop_supervised(server)
    assert :ets.info(PartitionLog.index_table(tables[:batches])) == :undefined
    assert :ets.info(tables[:batches], :size) == 2

    start_supervised!(spec)
    assert bases(tables, 0) == [0, 1]
    assert_consistent(tables)
    assert {:ok, 2, 1} = PartitionLog.produce(server, @topic, 0, ["row-2"], @et)
    assert bases(tables, 0) == [0, 1, 2]
    assert_consistent(tables)
  end

  test "readers never create or own the index; absent index reads empty" do
    uniq = Integer.to_string(System.unique_integer([:positive]))
    bare = [batches: String.to_atom("pl_bare_b_" <> uniq), next: String.to_atom("pl_bare_n_" <> uniq)]
    idx = PartitionLog.index_table(bare[:batches])

    assert [] == PartitionLog.fetch(bare, @topic, 0, 0)
    assert {:ok, []} = PartitionLog.fetch_checked(bare, @topic, 0, 0)
    assert 0 == PartitionLog.high_watermark(bare, @topic, 0)
    assert :ets.info(idx) == :undefined
  end

  test "reader process exit does not take down the server-owned index", %{
    server: server,
    tables: tables
  } do
    produce(server, 0, 1)
    idx = PartitionLog.index_table(tables[:batches])
    owner = :ets.info(idx, :owner)
    assert owner == Process.whereis(server)

    {pid, ref} = spawn_monitor(fn -> PartitionLog.fetch(tables, @topic, 0, 0) end)
    assert_receive {:DOWN, ^ref, :process, ^pid, _}, 5_000

    assert :ets.info(idx, :owner) == owner
    assert bases(tables, 0) == [0, 1]
  end

  test "count>1 batches: mid-batch fetch, replay twice, consistency" do
    uniq = Integer.to_string(System.unique_integer([:positive]))
    dir = Path.join(System.tmp_dir!(), "pl-count-" <> uniq)
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    sink = String.to_atom("pl_cnt_sink_" <> uniq)
    server = String.to_atom("pl_cnt_server_" <> uniq)
    tables = [batches: String.to_atom("pl_cnt_b_" <> uniq), next: String.to_atom("pl_cnt_n_" <> uniq)]

    start_supervised!(
      Supervisor.child_spec({JournalSink, dir: dir, name: sink, segment_ceiling: 8 * 1024 * 1024},
        id: sink
      )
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
             tables: tables,
             parser: {Smalt.PartitionLogIndexTest.CountParser, :parse, []},
             fan_out: nil,
             guard: nil,
             event_type: @et
           ]
         ]}
    })

    assert {:ok, 0, 3} = PartitionLog.produce(server, @topic, 0, ["batch:3:a"], @et)
    assert {:ok, 3, 2} = PartitionLog.produce(server, @topic, 0, ["batch:2:b"], @et)
    assert PartitionLog.high_watermark(tables, @topic, 0) == 5

    # Offsets inside a batch still return the batch that contains them.
    assert [0, 3] == bases(tables, 1)
    assert [0, 3] == bases(tables, 2)
    assert [3] == bases(tables, 3)
    assert [3] == bases(tables, 4)
    assert [] == bases(tables, 5)
    assert_consistent(tables)

    assert %{} = JournalSink.seal(sink)
    assert 0 = GenServer.call(server, :replay_sealed)
    assert 0 = GenServer.call(server, :replay_sealed)
    assert [0, 3] == bases(tables, 0)
    assert PartitionLog.high_watermark(tables, @topic, 0) == 5
    assert_consistent(tables)
  end

  test "trimmed offset is typed; retained offset and hwm are ok", %{server: server, tables: tables} do
    produce(server, 0, 4)

    assert {:error, :offset_trimmed, 2} = PartitionLog.fetch_checked(tables, @topic, 0, 1)
    assert {:ok, rows} = PartitionLog.fetch_checked(tables, @topic, 0, 2)
    assert Enum.map(rows, & &1.base_offset) == [2, 3, 4]
    assert {:ok, []} = PartitionLog.fetch_checked(tables, @topic, 0, 5)
    assert {:ok, []} = PartitionLog.fetch_checked(tables, @topic, 7, 0)
  end
end
