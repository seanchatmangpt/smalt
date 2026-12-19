#!/usr/bin/env elixir
# Mechanical, fail-closed lie detector for bench/**/*_bench.exs.
# Usage: elixir scripts/verify_bench_honesty.exs [--static-only]
#
# Checks:
#  1. Hard-fail static AST checks (Code.string_to_quoted/2 + Macro.prewalk/3):
#     - vacuous_assert_true: `assert true`, `assert 1 == 1`, `assert not false`, `assert :ok == :ok`
#     - hardcoded_zero_latency: keyword literal `min_us: 0` / `max_us: 0` / `min_us: 0.0` / `max_us: 0.0`
#     - sleep_call: `Process.sleep/1`, `:timer.sleep/1`
#     - silent_rescue_catch_ok: `rescue`/`catch` returning `:ok` / `nil` / `%{}` / `[]`
#     - system_halt_zero: `System.halt(0)` (prevents hiding failures with early exit 0)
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

defmodule BenchHonestyAST do
  @moduledoc false

  def check_file(content, rel, raw_lines) do
    case Code.string_to_quoted(content, file: rel, columns: true) do
      {:ok, ast} ->
        {_ast, findings} = Macro.prewalk(ast, [], &visit(&1, &2, rel, raw_lines))
        Enum.reverse(findings)

      {:error, {meta, message, token}} ->
        line = extract_line(meta)
        desc = "parse error: #{format_error(message)}#{token}"
        [finding(rel, line, :parse_error, desc, raw_lines)]
    end
  end

  # Skip definition heads so e.g. `def assert(true)` is not flagged as a vacuous assert call,
  # while still walking the function body.
  defp visit({def_kind, _meta, [_head, body]}, acc, _rel, _raw_lines)
       when def_kind in [:def, :defp, :defmacro, :defmacrop] do
    {body, acc}
  end

  defp visit({def_kind, _meta, [_head]}, acc, _rel, _raw_lines)
       when def_kind in [:def, :defp, :defmacro, :defmacrop] do
    {nil, acc}
  end

  # vacuous_assert_true: assert true, assert 1 == 1, assert not false, assert :ok == :ok
  defp visit({name, meta, [arg]} = node, acc, rel, raw_lines)
       when name in [:assert, :assert!] do
    acc =
      if vacuous_assert?(arg) do
        [finding(rel, extract_line(meta), :vacuous_assert_true, "vacuous assert (#{Macro.to_string(arg)})", raw_lines) | acc]
      else
        acc
      end

    {node, acc}
  end

  # sleep_call: Process.sleep/1, :timer.sleep/1
  defp visit({{:., _, [{:__aliases__, _, [:Process]}, :sleep]}, meta, [_]} = node, acc, rel, raw_lines) do
    {node, [finding(rel, extract_line(meta), :sleep_call, "Process.sleep/1 forbidden in benchmarks", raw_lines) | acc]}
  end

  defp visit({{:., _, [Process, :sleep]}, meta, [_]} = node, acc, rel, raw_lines) do
    {node, [finding(rel, extract_line(meta), :sleep_call, "Process.sleep/1 forbidden in benchmarks", raw_lines) | acc]}
  end

  defp visit({{:., _, [:timer, :sleep]}, meta, [_]} = node, acc, rel, raw_lines) do
    {node, [finding(rel, extract_line(meta), :sleep_call, ":timer.sleep/1 forbidden in benchmarks", raw_lines) | acc]}
  end

  # system_halt_zero: System.halt(0)
  defp visit({{:., _, [{:__aliases__, _, [:System]}, :halt]}, meta, [0]} = node, acc, rel, raw_lines) do
    {node, [finding(rel, extract_line(meta), :system_halt_zero, "System.halt(0) can mask benchmark failures", raw_lines) | acc]}
  end

  defp visit({{:., _, [System, :halt]}, meta, [0]} = node, acc, rel, raw_lines) do
    {node, [finding(rel, extract_line(meta), :system_halt_zero, "System.halt(0) can mask benchmark failures", raw_lines) | acc]}
  end

  # silent_rescue_catch_ok: rescue/catch returning :ok / nil / %{} / []
  defp visit({kind, clauses} = node, acc, rel, raw_lines)
       when kind in [:rescue, :catch] and is_list(clauses) do
    new_findings =
      Enum.flat_map(clauses, fn
        {:->, meta, [_patterns, body]} ->
          if silent_return?(body) do
            [finding(rel, extract_line(meta), :silent_rescue_catch_ok, "silent #{kind} returning #{Macro.to_string(body)}", raw_lines)]
          else
            []
          end

        _ ->
          []
      end)

    {node, new_findings ++ acc}
  end

  # hardcoded_zero_latency: keyword literal min_us: 0 / max_us: 0 / min_us: 0.0 / max_us: 0.0
  # Keyword pairs `{key, val}` carry no metadata themselves, so inspect them under their nearest
  # enclosing AST node that has `meta`.
  defp visit({_form, meta, args} = node, acc, rel, raw_lines) when is_list(meta) and is_list(args) do
    line = extract_line(meta)
    new_findings = find_zero_latency_in_args(args, line, rel, raw_lines)
    {node, new_findings ++ acc}
  end

  defp visit(node, acc, _rel, _raw_lines), do: {node, acc}

  defp find_zero_latency_in_args(items, line, rel, raw_lines) do
    Enum.flat_map(items, fn
      {key, val} when key in [:min_us, :max_us] and (val === 0 or val === 0.0) ->
        [finding(rel, line, :hardcoded_zero_latency, "hardcoded zero #{key}: #{inspect(val)}", raw_lines)]

      {key, nested} when is_atom(key) and is_list(nested) ->
        find_zero_latency_in_args(nested, line, rel, raw_lines)

      list when is_list(list) ->
        find_zero_latency_in_args(list, line, rel, raw_lines)

      _ ->
        []
    end)
  end

  defp vacuous_assert?(true), do: true
  defp vacuous_assert?({:not, _, [false]}), do: true
  defp vacuous_assert?({:!, _, [false]}), do: true

  defp vacuous_assert?({op, _, [lhs, rhs]}) when op in [:==, :===] do
    ast_literal?(lhs) and ast_literal?(rhs) and lhs == rhs
  end

  defp vacuous_assert?(_), do: false

  defp ast_literal?(v) when is_number(v) or is_atom(v) or is_binary(v), do: true
  defp ast_literal?([]), do: true
  defp ast_literal?(_), do: false

  defp silent_return?(:ok), do: true
  defp silent_return?(nil), do: true
  defp silent_return?([]), do: true
  defp silent_return?({:%{}, _, []}), do: true
  defp silent_return?({:__block__, _, [single]}), do: silent_return?(single)
  defp silent_return?(_), do: false

  defp extract_line(meta) when is_list(meta), do: Keyword.get(meta, :line, 1)
  defp extract_line(line) when is_integer(line), do: line
  defp extract_line(_), do: 1

  defp format_error({prefix, suffix}), do: "#{prefix}#{suffix}"
  defp format_error(msg) when is_binary(msg), do: msg
  defp format_error(other), do: inspect(other)

  defp finding(rel, line, id, desc, raw_lines) do
    text = raw_lines |> Enum.at(max(line - 1, 0), "") |> String.trim()
    {rel, line, id, desc, text}
  end
end

IO.puts("=== Mechanical Benchmark Lie Detector (#{length(benches)} files) ===")

static_failures =
  Enum.flat_map(benches, fn path ->
    rel = Path.relative_to(path, root)
    content = File.read!(path)
    raw_lines = String.split(content, "\n")
    BenchHonestyAST.check_file(content, rel, raw_lines)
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
