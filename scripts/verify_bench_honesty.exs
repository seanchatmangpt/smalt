#!/usr/bin/env elixir
# Mechanical, fail-closed lie detector for bench/**/*_bench.exs.
# Usage: elixir scripts/verify_bench_honesty.exs [--static-only]
#
# Checks:
#  1. Hard-fail static patterns:
#     - literal `assert!(true` / `assert(true` / `assert true`
#     - hardcoded `min_us: 0` / `max_us: 0` / `min: 0` / `max: 0`
#     - `Process.sleep(` / `:timer.sleep(`
#     - silent `rescue _ -> :ok` / `catch _, _ -> :ok`
#  2. Live execution (unless --static-only):
#     - runs every bench/**/*_bench.exs and requires exit code 0
#     - fails if stdout contains `********` (format overflow masking numbers)
#     - fails if stdout contains `[FAIL]` or `VERIFICATION FAILED` (case-insensitive)

static_only? = "--static-only" in System.argv()
root = Path.expand("..", __DIR__)
benches = Path.wildcard(Path.join(root, "bench/**/*_bench.exs")) |> Enum.sort()

if benches == [] do
  IO.puts(:stderr, "FAIL: no benchmarks found in bench/**/*_bench.exs")
  System.halt(1)
end

rules = [
  {:vacuous_assert_true, ~r/(?<!\bdef\s)(?<!\bdefp\s)\bassert!?\s*\(?\s*true\b/, "literal assert true"},
  {:hardcoded_zero_latency, ~r/\b(min_us|max_us)\s*:\s*0(?:\.0+)?(?![0-9._])/, "hardcoded zero min_us/max_us"},
  {:process_sleep, ~r/\b(?:Process\s*\.\s*sleep|:timer\s*\.\s*sleep)\s*\(/, "Process.sleep/:timer.sleep forbidden in benchmarks"},
  {:silent_rescue_ok, ~r/\brescue\s+_[a-zA-Z0-9_]*\s*->\s*:ok\b/, "silent rescue _ -> :ok"},
  {:silent_catch_ok, ~r/\bcatch\s+_[a-zA-Z0-9_]*\s*,\s*_[a-zA-Z0-9_]*\s*->\s*:ok\b/, "silent catch _, _ -> :ok"}
]

defmodule BenchHonestyHelper do
  # Strip Elixir `#` comments outside double-quoted strings.
  def strip_comment(line) do
    if String.starts_with?(String.trim_leading(line), "#") do
      ""
    else
      do_strip(line, false, false, [])
    end
  end

  defp do_strip("", _in_str, _esc, acc), do: acc |> Enum.reverse() |> IO.iodata_to_binary()
  defp do_strip(<<"\\", rest::binary>>, true, false, acc), do: do_strip(rest, true, true, ["\\" | acc])
  defp do_strip(<<ch::utf8, rest::binary>>, true, true, acc), do: do_strip(rest, true, false, [<<ch::utf8>> | acc])
  defp do_strip(<<"\"", rest::binary>>, in_str, false, acc), do: do_strip(rest, not in_str, false, ["\"" | acc])
  defp do_strip(<<"#", _::binary>>, false, false, acc), do: acc |> Enum.reverse() |> IO.iodata_to_binary() |> String.trim_trailing()
  defp do_strip(<<ch::utf8, rest::binary>>, in_str, false, acc), do: do_strip(rest, in_str, false, [<<ch::utf8>> | acc])

  def line_at(text, offset) do
    prefix = binary_part(text, 0, offset)
    prefix |> :binary.matches("\n") |> length() |> Kernel.+(1)
  end
end

IO.puts("=== Mechanical Benchmark Lie Detector (#{length(benches)} files) ===")

static_failures =
  Enum.flat_map(benches, fn path ->
    rel = Path.relative_to(path, root)
    raw_lines = path |> File.read!() |> String.split("\n")
    code_text = raw_lines |> Enum.map(&BenchHonestyHelper.strip_comment/1) |> Enum.join("\n")

    Enum.flat_map(rules, fn {id, regex, desc} ->
      Regex.scan(regex, code_text, return: :index)
      |> Enum.map(fn [{offset, _len} | _] ->
        idx = BenchHonestyHelper.line_at(code_text, offset)
        text = raw_lines |> Enum.at(idx - 1, "") |> String.trim()
        {rel, idx, id, desc, text}
      end)
    end)
  end)

if static_failures != [] do
  IO.puts(:stderr, "\nSTATIC LIE CHECK FAILED (#{length(static_failures)} finding(s)):")

  Enum.each(static_failures, fn {rel, idx, id, desc, text} ->
    IO.puts(:stderr, "  [#{id}] #{rel}:#{idx} — #{desc}\n    #{text}")
  end)

  System.halt(1)
else
  IO.puts("PASS [static]: 0 hard-fail lie patterns across #{length(benches)} benchmarks")
end

unless static_only? do
  IO.puts("\n--- Live Execution Gate ---")

  exec_results =
    Enum.map(benches, fn path ->
      rel = Path.relative_to(path, root)
      t0 = System.monotonic_time(:millisecond)
      {out, status} = System.cmd("elixir", [path], stderr_to_stdout: true)
      elapsed_ms = System.monotonic_time(:millisecond) - t0

      fail_marker_re = ~r/\[fail\]|verification failed|\*{8}/i
      overflow? = String.contains?(out, "********")
      has_fail_marker? = Regex.match?(fail_marker_re, out)
      ok? = status == 0 and not overflow? and not has_fail_marker?

      tag = if ok?, do: "PASS", else: "FAIL"
      IO.puts("  #{tag} | #{String.pad_trailing(rel, 46)} | exit=#{status} | #{elapsed_ms} ms")

      unless ok? do
        IO.puts(:stderr, "    overflow=#{overflow?} fail_marker=#{has_fail_marker?}")
        IO.puts(:stderr, out |> String.split("\n") |> Enum.take(-15) |> Enum.join("\n"))
      end

      ok?
    end)

  passed = Enum.count(exec_results, & &1)
  total = length(exec_results)
  IO.puts("\nLIVE RESULT: #{passed}/#{total} passed")

  if passed != total do
    System.halt(1)
  end
end

if static_only? do
  IO.puts("STATUS: STATIC_ONLY_PASS")
else
  IO.puts("STATUS: HONEST_PASS")
end
