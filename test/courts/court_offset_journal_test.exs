defmodule SmaltTest.Courts.OffsetJournalTest do
  use ExUnit.Case, async: false

  alias Smalt.Messaging.OffsetJournal
  alias SmaltTest.AssertEventually

  @test_dir "tmp/test_offset_journal"
  @restart_deadline 5_000

  # W49 supervision-native re-author. Root cause of the old court's rot: the
  # kafka supervisor (lib/smalt/messaging/kafka/supervisor.ex:51-52) boots
  # Smalt.Messaging.OffsetJournal as a :permanent child with start_link([])
  # (default data_dir), OffsetJournal pins name: __MODULE__ as a local-name
  # singleton (lib/smalt/messaging/offset_journal.ex:28), and init re-reads
  # the app env :offset_journal_dir (offset_journal.ex:73). A manual
  # stop/start_link dance in the court either ADOPTS the app-tree instance
  # (running against the build-tree default journal) or RACES the supervisor
  # restart. The court now redirects the app env in setup and lets
  # supervision own every restart.

  setup do
    original = Application.get_env(:smalt, :offset_journal_dir)
    File.rm_rf!(@test_dir)
    File.mkdir_p!(@test_dir)

    {pid, branch} =
      if old_pid = Process.whereis(OffsetJournal) do
        # Branch (a) — the witnessed default: supervisor-managed instance.
        # Redirect the app env, stop the whereis instance; the :permanent
        # child restart re-reads the app env in init, so the restarted
        # instance journals @test_dir.
        Application.put_env(:smalt, :offset_journal_dir, @test_dir)

        try do
          GenServer.stop(old_pid)
        catch
          :exit, _ -> :ok
        end

        restarted_pid =
          await_restart_pid(
            old_pid,
            "OFFSET-JOURNAL-COURT [branch=supervisor_managed]: " <>
              "Smalt.Messaging.Kafka.Supervisor did not restart its :permanent " <>
              "Smalt.Messaging.OffsetJournal child within #{@restart_deadline}ms " <>
              "after the court stop (old pid #{inspect(old_pid)}); " <>
              "the app-env redirect setup cannot proceed"
          )

        {restarted_pid, :supervisor_managed}
      else
        # Branch (b) — defensive: no app-tree instance (planes config may not
        # boot the kafka supervisor in test env); court-owned start_link keeps
        # the court lawful.
        {:ok, court_pid} = OffsetJournal.start_link(data_dir: @test_dir)
        {court_pid, :court_owned}
      end

    on_exit(fn ->
      # Restore the app env FIRST so the supervisor restart (branch a) comes
      # back on the original (default) journal dir — leaves the app tree
      # healthy for later kafka legs in suite context.
      restore_offset_journal_env(original)

      current = Process.whereis(OffsetJournal)

      if current do
        try do
          GenServer.stop(current)
        catch
          :exit, _ -> :ok
        end
      end

      # Branch (a): resilient bounded wait for the supervisor restart
      # (proceed if no restart comes). Branch (b): court-owned instance, no
      # restart due.
      if branch == :supervisor_managed and is_pid(current) do
        try do
          AssertEventually.assert_eventually(
            fn -> restart_pid(current) end,
            timeout: 1_000,
            interval: 20
          )
        rescue
          ExUnit.AssertionError -> :no_restart_observed
        end
      end

      File.rm_rf!(@test_dir)
    end)

    {:ok, pid: pid, branch: branch}
  end

  test "commits offsets across multiple dialects and recovers after crash", %{
    pid: pid,
    branch: branch
  } do
    # Leg 1: Commit Kafka offset
    :ok = OffsetJournal.commit(:kafka, "test-group", "test-topic", 0, 100)
    assert {:ok, 100} = OffsetJournal.fetch(:kafka, "test-group", "test-topic", 0)

    # Leg 2: Commit Kinesis offset
    :ok = OffsetJournal.commit(:kinesis, "kinesis-group", "stream-1", 0, 500)
    assert {:ok, 500} = OffsetJournal.fetch(:kinesis, "kinesis-group", "stream-1", 0)

    # Leg 3: Commit GCP PubSub offset
    :ok = OffsetJournal.commit(:pubsub, "sub-group", "topic-sub", 0, 1200)
    assert {:ok, 1200} = OffsetJournal.fetch(:pubsub, "sub-group", "topic-sub", 0)

    # Leg 4: Crash recovery simulation - brutal kill; supervision (branch a)
    # or the court helper (branch b) owns the restart.
    Process.unlink(pid)
    Process.exit(pid, :kill)
    refute Process.alive?(pid)

    # Verify journal file exists on disk and has data
    journal_path = Path.join(@test_dir, "offsets.journal")
    assert File.exists?(journal_path)
    assert File.stat!(journal_path).size > 0

    new_pid = restart_instance(pid, branch)

    # Assert offsets are immediately restored from journal replay
    assert {:ok, 100} = OffsetJournal.fetch(:kafka, "test-group", "test-topic", 0)
    assert {:ok, 500} = OffsetJournal.fetch(:kinesis, "kinesis-group", "stream-1", 0)
    assert {:ok, 1200} = OffsetJournal.fetch(:pubsub, "sub-group", "topic-sub", 0)

    # Assert restore_kafka_offsets restores {{group, topic, partition}, offset}
    kafka_records = OffsetJournal.restore_kafka_offsets()
    assert {{"test-group", "test-topic", 0}, 100} in kafka_records
  end

  test "recovers cleanly from truncated/corrupted tail of offsets.journal under crash", %{
    pid: pid,
    branch: branch
  } do
    # Commit valid records
    :ok = OffsetJournal.commit(:kafka, "g1", "t1", 0, 42)
    :ok = OffsetJournal.commit(:kinesis, "g2", "s1", 0, 84)

    # Brutal kill
    Process.unlink(pid)
    Process.exit(pid, :kill)
    refute Process.alive?(pid)

    # Restart #1: clean replay of the valid records (supervisor restart under
    # branch a, court re-link under branch b).
    new_pid = restart_instance(pid, branch)

    # Append corrupted / truncated partial frame to offsets.journal — AFTER
    # restart #1 and BEFORE the controlled restart #2, so the corrupt tail is
    # present at the boot being asserted. The running instance's fd is
    # append-mode, so this external append lands at EOF.
    journal_path = Path.join(@test_dir, "offsets.journal")

    File.write!(journal_path, <<0x4F, 0x46, 0x46, 0x53, 0x00, 0x00, 0xFF, 0xFF, 0xDE, 0xAD>>, [
      :append
    ])

    # Controlled restart #2: clean stop of the whereis instance; supervision
    # (branch a) or the court helper (branch b) brings the instance back.
    GenServer.stop(new_pid)
    restarted_pid = restart_instance(new_pid, branch)

    # Verify that valid pre-corruption records were completely recovered
    assert {:ok, 42} = OffsetJournal.fetch(:kafka, "g1", "t1", 0)
    assert {:ok, 84} = OffsetJournal.fetch(:kinesis, "g2", "s1", 0)
  end

  # ---------------------------------------------------------------------
  # Shared supervision-native restart. Branch (a): bounded-poll whereis for
  # a pid != old. Branch (b): start_link a fresh court-owned instance after
  # confirming the old is dead. Typed flunk naming the branch on deadline.
  defp restart_instance(old_pid, :supervisor_managed) do
    await_restart_pid(
      old_pid,
      "OFFSET-JOURNAL-COURT [branch=supervisor_managed]: " <>
        "Smalt.Messaging.Kafka.Supervisor did not restart the :permanent " <>
        "Smalt.Messaging.OffsetJournal child within #{@restart_deadline}ms " <>
        "after the kill (old pid #{inspect(old_pid)}); " <>
        "crash-recovery legs cannot proceed against a restarted instance"
    )
  end

  defp restart_instance(old_pid, :court_owned) do
    if Process.alive?(old_pid) do
      flunk(
        "OFFSET-JOURNAL-COURT [branch=court_owned]: refusing to re-link while " <>
          "the old instance #{inspect(old_pid)} is still alive"
      )
    end

    {:ok, new_pid} = OffsetJournal.start_link(data_dir: @test_dir)
    new_pid
  end

  # W47b non-vacuous predicate law: a poll accepting the old pid is vacuous.
  # Registration is not readiness: GenServer name registration happens BEFORE
  # init/1 completes, and once the old owner dies its named ETS table dies
  # with it — so (whereis != old AND the table exists) is only satisfiable by
  # the restarted instance's COMPLETED init. This guards fetch/4's direct
  # :ets.lookup from the test process (offset_journal.ex:45) against the
  # not-yet-created table (created mid-init at offset_journal.ex:80-81).
  defp restart_pid(old_pid) do
    case Process.whereis(OffsetJournal) do
      ^old_pid ->
        false

      new_pid when is_pid(new_pid) ->
        if :ets.info(:smalt_offset_checkpoints) == :undefined, do: false, else: new_pid

      nil ->
        false
    end
  end

  defp await_restart_pid(old_pid, on_deadline) do
    AssertEventually.assert_eventually(
      fn -> restart_pid(old_pid) end,
      timeout: @restart_deadline,
      interval: 20
    )
  rescue
    ExUnit.AssertionError -> flunk(on_deadline)
  end

  defp restore_offset_journal_env(nil),
    do: Application.delete_env(:smalt, :offset_journal_dir)

  defp restore_offset_journal_env(value),
    do: Application.put_env(:smalt, :offset_journal_dir, value)
end
