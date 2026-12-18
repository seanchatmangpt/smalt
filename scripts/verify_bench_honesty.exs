#!/usr/bin/env elixir
# Mechanical, fail-closed lie detector for bench/jtbd/*.exs.
# Usage: elixir scripts/verify_bench_honesty.exs [--static-only]
#
# Checks:
#  1. Hard-fail static patterns:
#     - literal `assert!(true` / `assert(true` / `assert true`
#     - hardcoded `min_us: 0` / `max_us: 0` / `min: 0` / `max: 0`
#     - `Process.sleep(`
#     - silent `rescue _ -> :ok` / `catch _, _ -> :ok`
#  2. Live execution (unless --static-only):
#     - runs every bench/jtbd/*.exs and requires exit code 0
#     - fails if stdout contains `********` (format overflow masking numbers)
#     - fails if stdout contains `[FAIL]` or `VERIFICATION FAILED`

static_only? = "--static-only" in System.argv()
root = Path.expand("..", __DIR__)
benches = Path.wildcard(Path.join(root, "bench/jtbd/*_bench.exs")) |> Enum.sort()

if benches == [] do
  IO.puts(:stderr, "FAIL: no benchmarks found in bench/jtbd/*_bench.exs")
  System.halt(1)
end

rules = [
  {:vacuous_assert_true, ~r/\bassert!?\s*\(?\s*true\b/, "literal assert true"},
  {:hardcoded_zero_latency, ~r/\b(min_us|max_us)\s*:\s*0(\.0)?\b/, "hardcoded zero min_us/max_us"},
  {:process_sleep, ~r/\bProcess\.sleep\s*\(/, "Process.sleep forbidden in benchmarks"},
  {:silent_rescue_ok, ~r/\brescue\s+_\s*->\s*:ok\b/, "silent rescue _ -> :ok"},
  {:silent_catch_ok, ~r/\bcatch\s+_,\s*_\s*->\s*:ok\b/, "silent catch _, _ -> :ok"}
]

IO.puts("=== Mechanical Benchmark Lie Detector (#{length(benches)} files) ===")

static_failures =
  Enum.flat_map(benches, fn path ->
    rel = Path.relative_to(path, root)
    lines = path |> File.read!() |> String.split("\n")

    lines
    |> Enum.with_index(1)
    |> Enum.flat_map(fn {line, idx} ->
      trimmed = String.trim_leading(line)

      if String.starts_with?(trimmed, "#") or Regex.match?(~r/^defp?\s+assert!/, trimmed) do
        []
      else
        Enum.flat_map(rules, fn {id, regex, desc} ->
          if Regex.match?(regex, line) do
            [{rel, idx, id, desc, String.trim(line)}]
          else
            []
          end
        end)
      end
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

      overflow? = String.contains?(out, "********")
      has_fail_marker? = String.contains?(out, "[FAIL]") or String.contains?(out, "VERIFICATION FAILED")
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

IO.puts("STATUS: HONEST_PASS")
