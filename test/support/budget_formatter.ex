defmodule SmaltTest.BudgetFormatter do
  @moduledoc """
  Per-test timing exporter for the test-budget gate
  (docs/jira/v26.10.18/rewrite-drafts/budget-gate.md).

  ExUnit formatters are GenServers that receive events via handle_cast in
  the shape {event_name, payload} (see ExUnit.CLIFormatter). This formatter
  tees {:test_finished, %ExUnit.Test{}} events to a TSV export:

      file:line\tduration_ms\tCase.test_name

  Durations come from ExUnit's own `time` field (microseconds) — no timing
  of our own. Written per-event, synchronously, so a crashed run yields a
  truncated (hence gate-failing) export, not a missing one.

  Failed tests are ALSO rendered to stdout, streamed per-event: mix's
  --formatter replaces the whole formatter list (mix/tasks/test.ex
  formatter_opts/1), so ExUnit.CLIFormatter never runs under the budget
  recipes — before O23 a red suite printed zero failure text and mix's
  exit status (2) was the only signal. Each failed test prints the same
  text the CLI formatter would print — test id, file:line, kind + message,
  code and stacktrace — through ExUnit.Formatter.format_test_failure/5
  with a no-color callback. Excluded/skipped handling and the export row
  are unchanged; a zero-failure run prints nothing beyond the
  export-written line.
  """

  use GenServer

  @impl true
  def init(_config) do
    path = System.get_env("SMALT_BUDGET_EXPORT") || "tmp/test-budget-export.tsv"
    File.mkdir_p!(Path.dirname(path))
    io = File.open!(path, [:write, :utf8])
    {:ok, %{io: io, path: path, failures: 0}}
  end

  # O23: a failed test under the budget recipe must be visible. Same
  # rendering path ExUnit.CLIFormatter uses (ExUnit.Formatter
  # .format_test_failure/5), streamed per-event, before the unchanged
  # export row is written.
  @impl true
  def handle_cast({:test_finished, %ExUnit.Test{state: {:failed, failures}} = test}, st) do
    IO.puts("\n")

    formatted =
      ExUnit.Formatter.format_test_failure(test, failures, st.failures + 1, 80, &format_cb/2)

    IO.puts(formatted)
    write_line(test, st)

    {:noreply, %{st | failures: st.failures + 1}}
  end

  @impl true
  def handle_cast({:test_finished, %ExUnit.Test{} = test}, st) do
    # Excluded/skipped tests never ran: no timing line (a 0ms ghost line in
    # the export would corrupt the manifest's STALE bookkeeping).
    case test.state do
      {:excluded, _} -> :skip
      {:skipped, _} -> :skip
      _ -> write_line(test, st)
    end

    {:noreply, st}
  end

  @impl true
  def handle_cast({:suite_finished, _times}, st) do
    File.close(st.io)
    IO.puts("== budget export written: #{st.path}")
    {:noreply, st}
  end

  def handle_cast(_event, st), do: {:noreply, st}

  defp write_line(test, st) do
    ms = div(test.time || 0, 1000)
    tid = "#{test.case}.#{test.name}"

    loc =
      case test.tags do
        %{file: f, line: l} -> "#{f}:#{l}"
        _ -> "unknown:0"
      end

    IO.write(st.io, "#{loc}\t#{ms}\t#{tid}\n")
    {:noreply, st}
  end

  # No-color formatter callback (ExUnit.Formatter contract: `:diff_enabled?`
  # answers a boolean; every other key decorates a message). Plain text so
  # recipe logs stay diff- and grep-friendly.
  defp format_cb(:diff_enabled?, _), do: false
  defp format_cb(_key, value) when is_binary(value), do: value
  defp format_cb(_key, value), do: inspect(value)
end
