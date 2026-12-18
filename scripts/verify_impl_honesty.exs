#!/usr/bin/env elixir
# Mechanical, fail-closed implementation honesty ratchet for lib/smalt/ and
# adapters/exposure_lens/lib/.
#
# Usage:
#   elixir scripts/verify_impl_honesty.exs [--max-to-atom N] [--max-sleep N] [--max-broad-swallow N] [--max-ets-no-heir N] [--strict-durability]
#
# Checks (comments excluded):
#   1. Silent swallows (`rescue _ -> :ok`, `catch _, _ -> :ok`)
#      -> HARD FAIL if > 0
#   2. Broad silent swallows:
#      - `rescue _ -> nil|[]|%{}|false|0|""|:error`
#      - `catch :exit, _ -> :ok|nil|[]|%{}|false`
#      - `catch _, _ -> nil|[]|%{}|false`
#      -> INFO/WARN by default; FAIL if > --max-broad-swallow N when flag is given
#   3. Live `String.to_atom` / `:erlang.binary_to_atom` / `List.to_atom` calls
#      -> prints exact count & hits; FAIL if > --max-to-atom N (default: 10)
#   4. `Process.sleep(` calls
#      -> prints exact count & hits; FAIL if > --max-sleep N (default: 6)
#   5. `:ets.new(` total vs with `:heir`
#      -> prints exact counts and coverage % (informational ratchet; FAIL if no-heir > --max-ets-no-heir N when given)
#   6. `durability_audit` (informational unless --strict-durability):
#      - `:file.sync` / `sync_dir` swallows (e.g. `_ = :file.sync(...)`)
#      - unlinked `Agent.start(` calls

defmodule ImplHonesty do
  @default_max_to_atom 10
  @default_max_sleep 6
  @target_dirs ["lib/smalt", "adapters/exposure_lens/lib"]

  @swallow_rules [
    {:silent_rescue_ok, :hard, ~r/\brescue\s+_[a-zA-Z0-9_]*\s*->\s*:ok\b/, "silent rescue _ -> :ok"},
    {:silent_catch_ok, :hard, ~r/\bcatch\s+_[a-zA-Z0-9_]*\s*,\s*_[a-zA-Z0-9_]*\s*->\s*:ok\b/, "silent catch _, _ -> :ok"},
    {:broad_rescue_default, :broad,
     ~r/\brescue\s+_[a-zA-Z0-9_]*\s*->\s*(?:(?:nil|false|0|:error)(?![a-zA-Z0-9_?!:.])|\[\s*\]|%\{\s*\}|"")/,
     "broad silent rescue _ -> nil|[]|%{}|false|0|\"\"|:error"},
    {:broad_catch_exit, :broad,
     ~r/\bcatch\s+:exit\s*,\s*_[a-zA-Z0-9_]*\s*->\s*(?:(?::ok|nil|false)(?![a-zA-Z0-9_?!:.])|\[\s*\]|%\{\s*\})/,
     "broad silent catch :exit, _ -> :ok|nil|[]|%{}|false"},
    {:broad_catch_default, :broad,
     ~r/\bcatch\s+_[a-zA-Z0-9_]*\s*,\s*_[a-zA-Z0-9_]*\s*->\s*(?:(?:nil|false)(?![a-zA-Z0-9_?!:.])|\[\s*\]|%\{\s*\})/,
     "broad silent catch _, _ -> nil|[]|%{}|false"}
  ]

  @to_atom_re ~r/\b(?:String\s*\.\s*to_atom|:erlang\s*\.\s*binary_to_atom|List\s*\.\s*to_atom)\s*\(/
  @sleep_re ~r/\bProcess\s*\.\s*sleep\s*\(/
  @ets_new_re ~r/:ets\.new\s*\(/
  @heir_re ~r/(?:\{:heir\b|\bheir:)/
  @file_sync_swallow_re ~r/_\s*=\s*:file\.sync\s*\(|_\s*=\s*sync_dir\s*\(/
  @agent_start_re ~r/\bAgent\.start\s*\(/

  def run(argv) do
    opts = parse_args!(argv)
    root = Path.expand("..", __DIR__)
    files = collect_files(root)

    if files == [] do
      IO.puts(:stderr, "FAIL: no .ex/.exs files found in #{Enum.join(@target_dirs, ", ")}")
      System.halt(1)
    end

    IO.puts("=== Implementation Honesty Ratchet (#{length(files)} files) ===")
    IO.puts("Targets: #{Enum.join(@target_dirs, ", ")}")

    results = Enum.map(files, &scan_file(&1, root))

    swallows = Enum.flat_map(results, & &1.swallows)
    hard_swallows = Enum.filter(swallows, fn {_, _, _, sev, _, _} -> sev == :hard end)
    broad_swallows = Enum.filter(swallows, fn {_, _, _, sev, _, _} -> sev == :broad end)
    to_atoms = Enum.flat_map(results, & &1.to_atoms)
    sleeps = Enum.flat_map(results, & &1.sleeps)
    ets_calls = Enum.flat_map(results, & &1.ets_calls)
    durability_hits = Enum.flat_map(results, & &1.durability_hits)

    swallow_ok? = report_swallows(hard_swallows)
    broad_ok? = report_broad_swallows(broad_swallows, opts.max_broad_swallow)
    to_atom_ok? = report_capped("to_atom calls", to_atoms, opts.max_to_atom)
    sleep_ok? = report_capped("Process.sleep calls", sleeps, opts.max_sleep)
    ets_ok? = report_ets(ets_calls, opts.max_ets_no_heir)
    durability_ok? = report_durability(durability_hits, opts.strict_durability)

    if swallow_ok? and broad_ok? and to_atom_ok? and sleep_ok? and ets_ok? and durability_ok? do
      IO.puts("\nSTATUS: HONEST_PASS")
      System.halt(0)
    else
      IO.puts(:stderr, "\nSTATUS: HONEST_FAIL")
      System.halt(1)
    end
  end

  defp parse_args!(argv) do
    {parsed, rest, invalid} =
      OptionParser.parse(argv,
        strict: [
          max_to_atom: :integer,
          max_sleep: :integer,
          max_broad_swallow: :integer,
          max_ets_no_heir: :integer,
          strict_durability: :boolean
        ]
      )

    if invalid != [] or rest != [] do
      IO.puts(
        :stderr,
        "Usage: elixir scripts/verify_impl_honesty.exs [--max-to-atom N] [--max-sleep N] [--max-broad-swallow N] [--max-ets-no-heir N] [--strict-durability]"
      )

      System.halt(2)
    end

    max_to_atom = Keyword.get(parsed, :max_to_atom, @default_max_to_atom)
    max_sleep = Keyword.get(parsed, :max_sleep, @default_max_sleep)
    max_broad_swallow = Keyword.get(parsed, :max_broad_swallow)
    max_ets_no_heir = Keyword.get(parsed, :max_ets_no_heir)
    strict_durability = Keyword.get(parsed, :strict_durability, false)

    if max_to_atom < 0 or max_sleep < 0 or
         (is_integer(max_broad_swallow) and max_broad_swallow < 0) or
         (is_integer(max_ets_no_heir) and max_ets_no_heir < 0) do
      IO.puts(:stderr, "FAIL: thresholds must be non-negative integers")
      System.halt(2)
    end

    %{
      max_to_atom: max_to_atom,
      max_sleep: max_sleep,
      max_broad_swallow: max_broad_swallow,
      max_ets_no_heir: max_ets_no_heir,
      strict_durability: strict_durability
    }
  end

  defp collect_files(root) do
    @target_dirs
    |> Enum.flat_map(fn dir ->
      base = Path.join(root, dir)
      Path.wildcard(Path.join(base, "**/*.{ex,exs}"))
    end)
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp scan_file(path, root) do
    rel = Path.relative_to(path, root)
    raw_lines = path |> File.read!() |> String.split("\n")
    code_lines = Enum.map(raw_lines, &strip_comment/1)
    code_text = Enum.join(code_lines, "\n")
    indexed_code = Enum.with_index(code_lines, 1)

    swallows =
      Enum.flat_map(@swallow_rules, fn {id, severity, re, desc} ->
        Regex.scan(re, code_text, return: :index)
        |> Enum.map(fn [{offset, _len} | _] ->
          idx = line_at(code_text, offset)
          {rel, idx, id, severity, desc, raw_lines |> Enum.at(idx - 1, "") |> String.trim()}
        end)
      end)

    to_atoms =
      Regex.scan(@to_atom_re, code_text, return: :index)
      |> Enum.map(fn [{offset, _len} | _] ->
        idx = line_at(code_text, offset)
        {rel, idx, raw_lines |> Enum.at(idx - 1, "") |> String.trim()}
      end)

    sleeps =
      Regex.scan(@sleep_re, code_text, return: :index)
      |> Enum.map(fn [{offset, _len} | _] ->
        idx = line_at(code_text, offset)
        {rel, idx, raw_lines |> Enum.at(idx - 1, "") |> String.trim()}
      end)

    ets_calls =
      for {line, idx} <- indexed_code,
          line != "",
          Regex.match?(@ets_new_re, line) do
        has_heir? = ets_call_has_heir?(code_lines, idx - 1)
        {rel, idx, has_heir?, String.trim(Enum.at(raw_lines, idx - 1))}
      end

    sync_swallows =
      Regex.scan(@file_sync_swallow_re, code_text, return: :index)
      |> Enum.map(fn [{offset, _len} | _] ->
        idx = line_at(code_text, offset)
        {rel, idx, :file_sync_swallow, raw_lines |> Enum.at(idx - 1, "") |> String.trim()}
      end)

    agent_starts =
      Regex.scan(@agent_start_re, code_text, return: :index)
      |> Enum.map(fn [{offset, _len} | _] ->
        idx = line_at(code_text, offset)
        {rel, idx, :unlinked_agent_start, raw_lines |> Enum.at(idx - 1, "") |> String.trim()}
      end)

    %{
      swallows: swallows,
      to_atoms: to_atoms,
      sleeps: sleeps,
      ets_calls: ets_calls,
      durability_hits: sync_swallows ++ agent_starts
    }
  end

  defp line_at(text, offset) do
    prefix = binary_part(text, 0, offset)
    prefix |> :binary.matches("\n") |> length() |> Kernel.+(1)
  end

  # Strip Elixir `#` comments outside double-quoted strings.
  defp strip_comment(line) do
    trimmed = String.trim_leading(line)

    if String.starts_with?(trimmed, "#") do
      ""
    else
      do_strip_comment(line, false, false, [])
    end
  end

  defp do_strip_comment("", _in_str, _esc, acc) do
    acc |> Enum.reverse() |> IO.iodata_to_binary()
  end

  defp do_strip_comment(<<"\\", rest::binary>>, true, false, acc) do
    do_strip_comment(rest, true, true, ["\\" | acc])
  end

  defp do_strip_comment(<<ch::utf8, rest::binary>>, true, true, acc) do
    do_strip_comment(rest, true, false, [<<ch::utf8>> | acc])
  end

  defp do_strip_comment(<<"\"", rest::binary>>, in_str, false, acc) do
    do_strip_comment(rest, not in_str, false, ["\"" | acc])
  end

  defp do_strip_comment(<<"#", _rest::binary>>, false, false, acc) do
    acc |> Enum.reverse() |> IO.iodata_to_binary() |> String.trim_trailing()
  end

  defp do_strip_comment(<<ch::utf8, rest::binary>>, in_str, false, acc) do
    do_strip_comment(rest, in_str, false, [<<ch::utf8>> | acc])
  end

  # Determine whether the `:ets.new(...)` call at `start_idx` (0-based) includes `:heir`.
  # Checks the full balanced `:ets.new(...)` call expression spanning multiple lines.
  # If the call does not contain a literal `{:heir, ...}` / `heir:` directly, extracts
  # the second argument (`opts_expr`) and checks whether any variable referenced in it
  # (e.g. `heir`, `heir_opts`, `opts` built via `case Process.whereis(...) do ... end`)
  # is bound earlier in the same function to an expression containing `{:heir, ...}` / `heir:`.
  defp ets_call_has_heir?(code_lines, start_idx) do
    call_text = extract_ets_call(code_lines, start_idx)

    cond do
      Regex.match?(@heir_re, call_text) ->
        true

      true ->
        case extract_opts_arg(call_text) do
          nil ->
            false

          opts_expr ->
            vars = extract_identifiers(opts_expr)
            fn_start = find_enclosing_def(code_lines, start_idx)

            Enum.any?(vars, fn var ->
              var_bound_with_heir?(code_lines, fn_start, start_idx, var)
            end)
        end
    end
  end

  defp extract_opts_arg(call_text) do
    case Regex.run(~r/:ets\.new\s*\(/, call_text, return: :index) do
      [{pos, len}] ->
        after_open = binary_part(call_text, pos + len, byte_size(call_text) - (pos + len))
        split_second_arg(after_open, 0, 0, 0, false, false, false)

      _ ->
        nil
    end
  end

  defp split_second_arg("", _p, _b, _c, _in_s, _esc, _found), do: nil
  defp split_second_arg(<<"\\", r::binary>>, p, b, c, true, false, f), do: split_second_arg(r, p, b, c, true, true, f)
  defp split_second_arg(<<_::utf8, r::binary>>, p, b, c, true, true, f), do: split_second_arg(r, p, b, c, true, false, f)
  defp split_second_arg(<<"\"", r::binary>>, p, b, c, s, false, f), do: split_second_arg(r, p, b, c, not s, false, f)
  defp split_second_arg(<<"(", r::binary>>, p, b, c, false, false, f), do: split_second_arg(r, p + 1, b, c, false, false, f)
  defp split_second_arg(<<")", _::binary>>, 0, 0, 0, false, false, _f), do: nil
  defp split_second_arg(<<")", r::binary>>, p, b, c, false, false, f), do: split_second_arg(r, max(p - 1, 0), b, c, false, false, f)
  defp split_second_arg(<<"[", r::binary>>, p, b, c, false, false, f), do: split_second_arg(r, p, b + 1, c, false, false, f)
  defp split_second_arg(<<"]", r::binary>>, p, b, c, false, false, f), do: split_second_arg(r, p, max(b - 1, 0), c, false, false, f)
  defp split_second_arg(<<"{", r::binary>>, p, b, c, false, false, f), do: split_second_arg(r, p, b, c + 1, false, false, f)
  defp split_second_arg(<<"}", r::binary>>, p, b, c, false, false, f), do: split_second_arg(r, p, b, max(c - 1, 0), false, false, f)

  defp split_second_arg(<<",", rest::binary>>, 0, 0, 0, false, false, false) do
    rest
  end

  defp split_second_arg(<<_::utf8, r::binary>>, p, b, c, s, false, f) do
    split_second_arg(r, p, b, c, s, false, f)
  end

  defp extract_identifiers(expr) do
    Regex.scan(~r/(?<![:\w@])[a-z_][a-zA-Z0-9_]*\b/, expr)
    |> List.flatten()
    |> Enum.reject(&(&1 in ["true", "false", "nil", "and", "or", "not", "do", "end", "if", "else", "case", "when", "fn"]))
    |> Enum.uniq()
  end

  defp find_enclosing_def(code_lines, start_idx) do
    min_idx = max(start_idx - 80, 0)

    Enum.find_value(start_idx..min_idx//-1, min_idx, fn i ->
      line = Enum.at(code_lines, i, "")
      if Regex.match?(~r/^\s*defp?\s+/, line), do: i, else: nil
    end)
  end

  defp var_bound_with_heir?(_code_lines, fn_start, call_idx, _var) when fn_start >= call_idx do
    false
  end

  defp var_bound_with_heir?(code_lines, fn_start, call_idx, var) do
    assign_re = Regex.compile!("^\\s*#{Regex.escape(var)}\\s*=(?!=)")

    Enum.any?(fn_start..(call_idx - 1), fn i ->
      line = Enum.at(code_lines, i, "")

      if Regex.match?(assign_re, line) do
        slice_end = min(i + 15, call_idx)
        rhs = Enum.slice(code_lines, i, slice_end - i) |> Enum.join("\n")
        Regex.match?(@heir_re, rhs)
      else
        false
      end
    end)
  end

  defp extract_ets_call(code_lines, start_idx) do
    max_lines = min(length(code_lines) - start_idx, 20)
    window = Enum.slice(code_lines, start_idx, max_lines)
    first = hd(window)

    case Regex.run(~r/:ets\.new\s*\(/, first, return: :index) do
      [{pos, len}] ->
        rest_first = binary_part(first, pos, byte_size(first) - pos)
        after_open = binary_part(first, pos + len, byte_size(first) - (pos + len))
        collect_balanced(after_open, tl(window), 1, [rest_first])

      _ ->
        first
    end
  end

  defp collect_balanced(_chunk, _rest_lines, 0, acc) do
    acc |> Enum.reverse() |> Enum.join("\n")
  end

  defp collect_balanced("", [], _depth, acc) do
    acc |> Enum.reverse() |> Enum.join("\n")
  end

  defp collect_balanced("", [next | rest_lines], depth, acc) do
    collect_balanced(next, rest_lines, depth, [next | acc])
  end

  defp collect_balanced(chunk, rest_lines, depth, acc) do
    new_depth = paren_delta(chunk, depth)

    if new_depth <= 0 do
      acc |> Enum.reverse() |> Enum.join("\n")
    else
      collect_balanced("", rest_lines, new_depth, acc)
    end
  end

  defp paren_delta(str, depth) do
    do_paren_delta(str, depth, false, false)
  end

  defp do_paren_delta("", depth, _in_str, _esc), do: depth
  defp do_paren_delta(<<"\\", rest::binary>>, depth, true, false), do: do_paren_delta(rest, depth, true, true)
  defp do_paren_delta(<<_::utf8, rest::binary>>, depth, true, true), do: do_paren_delta(rest, depth, true, false)
  defp do_paren_delta(<<"\"", rest::binary>>, depth, in_str, false), do: do_paren_delta(rest, depth, not in_str, false)
  defp do_paren_delta(<<"(", rest::binary>>, depth, false, false), do: do_paren_delta(rest, depth + 1, false, false)
  defp do_paren_delta(<<")", rest::binary>>, depth, false, false), do: max(depth - 1, 0) |> then(&if(&1 == 0, do: 0, else: do_paren_delta(rest, &1, false, false)))
  defp do_paren_delta(<<_::utf8, rest::binary>>, depth, in_str, false), do: do_paren_delta(rest, depth, in_str, false)

  defp report_swallows([]) do
    IO.puts("PASS [silent_swallows]: 0 hits (max: 0)")
    true
  end

  defp report_swallows(hits) do
    IO.puts(:stderr, "FAIL [silent_swallows]: #{length(hits)} hit(s) (max: 0)")

    Enum.each(hits, fn {rel, idx, id, _sev, desc, text} ->
      IO.puts(:stderr, "  [#{id}] #{rel}:#{idx} — #{desc}\n    #{text}")
    end)

    false
  end

  defp report_broad_swallows(hits, nil) do
    count = length(hits)
    label = if count == 0, do: "INFO", else: "WARN"

    IO.puts("\n#{label} [broad_silent_swallows]: #{count} hit(s) (uncapped; pass --max-broad-swallow N to enforce)")

    Enum.each(hits, fn {rel, idx, id, _sev, desc, text} ->
      IO.puts("  [#{id}] #{rel}:#{idx} — #{desc}\n    #{text}")
    end)

    true
  end

  defp report_broad_swallows(hits, max_allowed) do
    count = length(hits)
    ok? = count <= max_allowed
    status = if ok?, do: "PASS", else: "FAIL"
    stream = if ok?, do: :stdio, else: :stderr

    IO.puts(stream, "\n#{status} [broad_silent_swallows]: #{count} hit(s) (max: #{max_allowed})")

    Enum.each(hits, fn {rel, idx, id, _sev, desc, text} ->
      IO.puts(stream, "  [#{id}] #{rel}:#{idx} — #{desc}\n    #{text}")
    end)

    ok?
  end

  defp report_capped(label, hits, max_allowed) do
    count = length(hits)
    ok? = count <= max_allowed
    status = if ok?, do: "PASS", else: "FAIL"
    stream = if ok?, do: :stdio, else: :stderr

    IO.puts(stream, "\n#{status} [#{label}]: #{count} hit(s) (max: #{max_allowed})")

    Enum.each(hits, fn {rel, idx, text} ->
      IO.puts(stream, "  #{rel}:#{idx} — #{text}")
    end)

    ok?
  end

  defp report_ets(ets_calls, nil) do
    total = length(ets_calls)
    with_heir = Enum.count(ets_calls, fn {_, _, has_heir?, _} -> has_heir? end)
    no_heir = total - with_heir
    pct = if total == 0, do: 100.0, else: Float.round(with_heir * 100.0 / total, 1)

    IO.puts("\nINFO [ets_heir_coverage]: #{with_heir}/#{total} :ets.new calls have :heir (#{pct}%, #{no_heir} without)")
    true
  end

  defp report_ets(ets_calls, max_no_heir) do
    total = length(ets_calls)
    with_heir = Enum.count(ets_calls, fn {_, _, has_heir?, _} -> has_heir? end)
    missing = Enum.reject(ets_calls, fn {_, _, has_heir?, _} -> has_heir? end)
    no_heir = length(missing)
    pct = if total == 0, do: 100.0, else: Float.round(with_heir * 100.0 / total, 1)
    ok? = no_heir <= max_no_heir
    status = if ok?, do: "PASS", else: "FAIL"
    stream = if ok?, do: :stdio, else: :stderr

    IO.puts(
      stream,
      "\n#{status} [ets_heir_coverage]: #{with_heir}/#{total} :ets.new calls have :heir (#{pct}%, #{no_heir} without, max_no_heir: #{max_no_heir})"
    )

    Enum.each(missing, fn {rel, idx, _has_heir?, text} ->
      IO.puts(stream, "  #{rel}:#{idx} — #{text}")
    end)

    ok?
  end

  defp report_durability(hits, strict?) do
    sync_count = Enum.count(hits, fn {_, _, kind, _} -> kind == :file_sync_swallow end)
    agent_count = Enum.count(hits, fn {_, _, kind, _} -> kind == :unlinked_agent_start end)
    total = length(hits)

    ok? = not strict? or total == 0
    label = if strict?, do: if(ok?, do: "PASS", else: "FAIL"), else: "INFO"
    stream = if ok?, do: :stdio, else: :stderr

    IO.puts(
      stream,
      "\n#{label} [durability_audit]: #{total} finding(s) (file_sync_swallows=#{sync_count}, unlinked_agent_start=#{agent_count})"
    )

    Enum.each(hits, fn {rel, idx, kind, text} ->
      IO.puts(stream, "  [#{kind}] #{rel}:#{idx} — #{text}")
    end)

    ok?
  end
end

ImplHonesty.run(System.argv())
