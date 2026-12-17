# SMALT-W23-BUDGETFMT-VISIBILITY: unit gate for SmaltTest.BudgetFormatter
# (test/support/budget_formatter.ex).
#
# Chicago style: the real formatter GenServer is started and fed real ExUnit
# events — real %ExUnit.Test{} structs with real {:failed, [{kind, reason,
# stack}]} payloads, no mocks — and assertions hit final state (captured
# stdout + the export file bytes), never call counts.
#
# Sync uses :sys.get_state/1 (FIFO mailbox: the reply is produced only after
# every preceding cast has been processed) plus GenServer.stop/3 as a second
# barrier. No sleeps (no-sleep doctrine).
#
# The failure-rendering path reuses the real ExUnit.Formatter machinery, so
# this gate pins only the load-bearing parts: the counter prefix, the test
# id, the file:line location, the kind + message banner, and the byte-exact
# 3-column export rows for passing + failed tests. Excluded/skipped keep
# their no-row, no-output contract; a zero-failure run prints nothing.
defmodule SmaltTest.Internal.BudgetFormatterTest do
  # async: false — the suite sets SMALT_BUDGET_EXPORT (VM process env) and
  # starts the real formatter GenServer with a captured group leader.
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  @export "tmp/w23-unit-export.tsv"

  setup do
    on_exit(fn ->
      File.rm(@export)
      System.delete_env("SMALT_BUDGET_EXPORT")
    end)

    :ok
  end

  test "failed test renders to stdout; export keeps exact 3-column rows for pass+fail" do
    pass = test_struct(:pass, line: 40, time_us: 12_345)
    fail = test_struct(:fail, line: 50, time_us: 1_500)

    {output, export} = feed([{:test_finished, pass}, {:test_finished, fail}])

    # (a) failure text landed on stdout: counter, test id, file:line,
    # kind + message banner.
    assert output =~ "  1) fail (SmaltTest.Internal.BudgetFormatterTest)"
    assert output =~ "test/internal/budget_formatter_test.exs:50"
    assert output =~ "** (RuntimeError) boom"

    # (b) export has exactly the passing+failed rows, byte-exact 3-column
    # shape (file:line, ms, Case.test_name). Failed tests still export.
    # "#{__MODULE__}" interpolates as "Elixir.SmaltTest.Internal.BudgetFormatterTest"
    # — the same shape write_line emits for real ExUnit cases (witnessed in
    # the w23-export.tsv row of the falsifier run).
    assert export ==
             "test/internal/budget_formatter_test.exs:40\t12\t#{__MODULE__}.test_pass\n" <>
               "test/internal/budget_formatter_test.exs:50\t1\t#{__MODULE__}.test_fail\n"
  end

  test "zero-failure feed prints nothing; export row for the pass only" do
    pass = test_struct(:pass, line: 40, time_us: 12_345)

    {output, export} = feed([{:test_finished, pass}])

    assert output == ""
    assert export == "test/internal/budget_formatter_test.exs:40\t12\t#{__MODULE__}.test_pass\n"
  end

  test "excluded and skipped tests keep their no-row, no-output contract" do
    excluded =
      test_struct(:pass, line: 40, time_us: 12_345)
      |> Map.put(:state, {:excluded, "by filter"})

    skipped =
      test_struct(:pass, line: 40, time_us: 12_345)
      |> Map.put(:state, {:skipped, "on purpose"})

    {output, export} = feed([{:test_finished, excluded}, {:test_finished, skipped}])

    assert output == ""
    assert export == ""
  end

  defp test_struct(kind, line: line, time_us: time_us) do
    name = :"test_#{kind}"

    state =
      if kind == :fail do
        {:failed, [{:error, %RuntimeError{message: "boom"}, []}]}
      else
        nil
      end

    %ExUnit.Test{
      name: name,
      case: __MODULE__,
      module: __MODULE__,
      description: Atom.to_string(kind),
      state: state,
      time: time_us,
      tags: %{file: "test/internal/budget_formatter_test.exs", line: line, test_type: :test}
    }
  end

  defp feed(events) do
    output =
      capture_io(fn ->
        System.put_env("SMALT_BUDGET_EXPORT", @export)
        {:ok, pid} = GenServer.start_link(SmaltTest.BudgetFormatter, :ok)
        System.delete_env("SMALT_BUDGET_EXPORT")

        Enum.each(events, &GenServer.cast(pid, &1))

        # FIFO mailbox: get_state replies only after every cast above has
        # been processed — a real sync point, no sleep.
        :sys.get_state(pid)
        GenServer.stop(pid, :normal, 1_000)
      end)

    {output, File.read!(@export)}
  end
end
