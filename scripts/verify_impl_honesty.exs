#!/usr/bin/env elixir
# Mechanical, fail-closed implementation honesty ratchet for lib/smalt/ and
# adapters/exposure_lens/lib/.
#
# Usage:
#   elixir scripts/verify_impl_honesty.exs [--max-to-atom N] [--max-sleep N] [--max-broad-swallow N] [--max-ets-no-heir N] [--strict-durability]
#
# Checks (via Elixir AST — Code.string_to_quoted/2 + Macro.prewalk/3):
#   1. Silent swallows (`rescue _ -> :ok`, `catch _, _ -> :ok`)
#      -> HARD FAIL if > 0
#   2. Broad silent swallows:
#      - `rescue _ -> nil|[]|%{}|false|0|""|:error`
#      - `catch :exit, _ -> :ok|nil|[]|%{}|false`
#      - `catch _, _ -> nil|[]|%{}|false`
#      -> INFO/WARN by default; FAIL if > --max-broad-swallow N when flag is given
#   3. Live `String.to_atom` / `:erlang.binary_to_atom` / `List.to_atom` calls
#      -> prints exact count & hits; FAIL if > --max-to-atom N (default: 10)
#   4. `Process.sleep/1` and `:timer.sleep/1` calls
#      -> prints exact count & hits; FAIL if > --max-sleep N (default: 6)
#   5. `:ets.new/2` total vs with `:heir` (literal or 1-hop local binding in same def/defp)
#      -> prints exact counts and coverage % (informational ratchet; FAIL if no-heir > --max-ets-no-heir N when given)
#   6. `durability_audit` (informational unless --strict-durability):
#      - `:file.sync` / `sync_dir` swallows (e.g. `_ = :file.sync(...)`)
#      - unlinked `Agent.start(` calls
#   7. Parse failures (files that fail `Code.string_to_quoted/2`)
#      -> HARD FAIL loudly

defmodule ImplHonesty do
  @default_max_to_atom 10
  @default_max_sleep 6
  @target_dirs ["lib/smalt", "adapters/exposure_lens/lib"]

  @broad_rescue_values [:error, false, nil, 0, ""]
  @broad_catch_exit_values [:ok, false, nil]
  @broad_catch_default_values [false, nil]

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

    parse_errors = Enum.flat_map(results, & &1.parse_errors)
    swallows = Enum.flat_map(results, & &1.swallows)
    hard_swallows = Enum.filter(swallows, fn {_, _, _, sev, _, _} -> sev == :hard end)
    broad_swallows = Enum.filter(swallows, fn {_, _, _, sev, _, _} -> sev == :broad end)
    to_atoms = Enum.flat_map(results, & &1.to_atoms)
    sleeps = Enum.flat_map(results, & &1.sleeps)
    ets_calls = Enum.flat_map(results, & &1.ets_calls)
    durability_hits = Enum.flat_map(results, & &1.durability_hits)

    parse_ok? = report_parse_errors(parse_errors)
    swallow_ok? = report_swallows(hard_swallows)
    broad_ok? = report_broad_swallows(broad_swallows, opts.max_broad_swallow)
    to_atom_ok? = report_capped("to_atom calls", to_atoms, opts.max_to_atom)
    sleep_ok? = report_capped("Process.sleep calls", sleeps, opts.max_sleep)
    ets_ok? = report_ets(ets_calls, opts.max_ets_no_heir)
    durability_ok? = report_durability(durability_hits, opts.strict_durability)

    if parse_ok? and swallow_ok? and broad_ok? and to_atom_ok? and sleep_ok? and ets_ok? and durability_ok? do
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
    source = File.read!(path)
    raw_lines = String.split(source, "\n")

    case Code.string_to_quoted(source,
           file: rel,
           columns: true,
           token_metadata: true,
           emit_warnings: false
         ) do
      {:ok, ast} ->
        initial = %{
          parse_errors: [],
          swallows: [],
          to_atoms: [],
          sleeps: [],
          ets_calls: [],
          durability_hits: []
        }

        acc = walk_ast(ast, rel, raw_lines, %{}, initial)

        %{
          parse_errors: [],
          swallows: Enum.reverse(acc.swallows),
          to_atoms: Enum.reverse(acc.to_atoms),
          sleeps: Enum.reverse(acc.sleeps),
          ets_calls: Enum.reverse(acc.ets_calls),
          durability_hits: Enum.reverse(acc.durability_hits)
        }

      {:error, {location, error_info, token}} ->
        line = extract_error_line(location)
        reason = format_parse_error(error_info, token)

        %{
          parse_errors: [{rel, line, reason}],
          swallows: [],
          to_atoms: [],
          sleeps: [],
          ets_calls: [],
          durability_hits: []
        }
    end
  end

  defp extract_error_line(loc) when is_list(loc), do: Keyword.get(loc, :line, 0)
  defp extract_error_line(loc) when is_integer(loc), do: loc
  defp extract_error_line(_), do: 0

  defp format_parse_error({prefix, suffix}, token), do: "#{prefix}#{token}#{suffix}"
  defp format_parse_error(msg, token) when is_binary(msg), do: "#{msg}#{token}"
  defp format_parse_error(other, token), do: "#{inspect(other)}#{token}"

  # Walk AST while maintaining 1-hop local variable bindings for the enclosing def/defp.
  # Whenever a def/defp/defmacro/defmacrop is entered, we collect its local bindings via
  # Macro.prewalk/3 so :ets.new/2 calls in that function can resolve 1-hop option vars.
  defp walk_ast({def_kind, _meta, [head, body_kw]}, rel, raw_lines, _fn_bindings, acc)
       when def_kind in [:def, :defp, :defmacro, :defmacrop] and is_list(body_kw) do
    acc = check_try_keywords(body_kw, rel, raw_lines, acc)
    bindings = collect_fn_bindings(body_kw)
    acc = walk_node_children(head, rel, raw_lines, %{}, acc)
    walk_body_kw(body_kw, rel, raw_lines, bindings, acc)
  end

  defp walk_ast({:try, _meta, [body_kw]}, rel, raw_lines, fn_bindings, acc)
       when is_list(body_kw) do
    acc = check_try_keywords(body_kw, rel, raw_lines, acc)
    walk_body_kw(body_kw, rel, raw_lines, fn_bindings, acc)
  end

  defp walk_ast(node, rel, raw_lines, fn_bindings, acc) do
    acc = inspect_node(node, rel, raw_lines, fn_bindings, acc)
    walk_node_children(node, rel, raw_lines, fn_bindings, acc)
  end

  defp walk_body_kw(body_kw, rel, raw_lines, fn_bindings, acc) do
    Enum.reduce(body_kw, acc, fn
      {_key, val}, a -> walk_ast(val, rel, raw_lines, fn_bindings, a)
      other, a -> walk_ast(other, rel, raw_lines, fn_bindings, a)
    end)
  end

  defp walk_node_children({form, _meta, args}, rel, raw_lines, fn_bindings, acc) when is_list(args) do
    acc =
      if is_tuple(form) or is_list(form) do
        walk_ast(form, rel, raw_lines, fn_bindings, acc)
      else
        acc
      end

    Enum.reduce(args, acc, fn child, a -> walk_ast(child, rel, raw_lines, fn_bindings, a) end)
  end

  defp walk_node_children(list, rel, raw_lines, fn_bindings, acc) when is_list(list) do
    Enum.reduce(list, acc, fn item, a -> walk_ast(item, rel, raw_lines, fn_bindings, a) end)
  end

  defp walk_node_children({left, right}, rel, raw_lines, fn_bindings, acc) do
    acc = walk_ast(left, rel, raw_lines, fn_bindings, acc)
    walk_ast(right, rel, raw_lines, fn_bindings, acc)
  end

  defp walk_node_children(_leaf, _rel, _raw_lines, _fn_bindings, acc), do: acc

  defp inspect_node(node, rel, raw_lines, fn_bindings, acc) do
    acc
    |> check_to_atom(node, rel, raw_lines)
    |> check_sleep(node, rel, raw_lines)
    |> check_ets_new(node, rel, raw_lines, fn_bindings)
    |> check_durability(node, rel, raw_lines)
  end

  defp line_from_meta(meta) when is_list(meta), do: Keyword.get(meta, :line, 0)
  defp line_from_meta(_), do: 0

  defp line_text(raw_lines, line) when is_integer(line) and line > 0 do
    raw_lines |> Enum.at(line - 1, "") |> String.trim()
  end

  defp line_text(_raw_lines, _line), do: ""

  # 1 & 2. Silent and broad silent swallows in rescue/catch clauses
  defp check_try_keywords(body_kw, rel, raw_lines, acc) do
    acc =
      case Keyword.get(body_kw, :rescue) do
        clauses when is_list(clauses) ->
          Enum.reduce(clauses, acc, &check_rescue_clause(&1, rel, raw_lines, &2))

        _ ->
          acc
      end

    case Keyword.get(body_kw, :catch) do
      clauses when is_list(clauses) ->
        Enum.reduce(clauses, acc, &check_catch_clause(&1, rel, raw_lines, &2))

      _ ->
        acc
    end
  end

  defp check_rescue_clause({:->, meta, [[lhs], body]}, rel, raw_lines, acc) do
    if wildcard_var?(lhs) do
      line = line_from_meta(meta)
      text = line_text(raw_lines, line)

      cond do
        body == :ok ->
          hit = {rel, line, :silent_rescue_ok, :hard, "silent rescue _ -> :ok", text}
          %{acc | swallows: [hit | acc.swallows]}

        broad_rescue_body?(body) ->
          hit =
            {rel, line, :broad_rescue_default, :broad,
             "broad silent rescue _ -> nil|[]|%{}|false|0|\"\"|:error", text}

          %{acc | swallows: [hit | acc.swallows]}

        true ->
          acc
      end
    else
      acc
    end
  end

  defp check_rescue_clause(_other, _rel, _raw_lines, acc), do: acc

  defp check_catch_clause({:->, meta, [[kind, reason], body]}, rel, raw_lines, acc) do
    line = line_from_meta(meta)
    text = line_text(raw_lines, line)

    cond do
      wildcard_var?(kind) and wildcard_var?(reason) and body == :ok ->
        hit = {rel, line, :silent_catch_ok, :hard, "silent catch _, _ -> :ok", text}
        %{acc | swallows: [hit | acc.swallows]}

      kind == :exit and wildcard_var?(reason) and broad_catch_exit_body?(body) ->
        hit =
          {rel, line, :broad_catch_exit, :broad,
           "broad silent catch :exit, _ -> :ok|nil|[]|%{}|false", text}

        %{acc | swallows: [hit | acc.swallows]}

      wildcard_var?(kind) and wildcard_var?(reason) and broad_catch_default_body?(body) ->
        hit =
          {rel, line, :broad_catch_default, :broad,
           "broad silent catch _, _ -> nil|[]|%{}|false", text}

        %{acc | swallows: [hit | acc.swallows]}

      true ->
        acc
    end
  end

  defp check_catch_clause(_other, _rel, _raw_lines, acc), do: acc

  defp wildcard_var?({name, _meta, ctx}) when is_atom(name) and is_atom(ctx) do
    name |> Atom.to_string() |> String.starts_with?("_")
  end

  defp wildcard_var?(_), do: false

  defp empty_map_ast?({:%{}, _meta, []}), do: true
  defp empty_map_ast?(_), do: false

  defp broad_rescue_body?(body) do
    body in @broad_rescue_values or body == [] or empty_map_ast?(body)
  end

  defp broad_catch_exit_body?(body) do
    body in @broad_catch_exit_values or body == [] or empty_map_ast?(body)
  end

  defp broad_catch_default_body?(body) do
    body in @broad_catch_default_values or body == [] or empty_map_ast?(body)
  end

  # 3. to_atom calls: String.to_atom, :erlang.binary_to_atom, List.to_atom
  defp check_to_atom(acc, {{:., _dm, [{:__aliases__, _, [:String]}, :to_atom]}, meta, args}, rel, raw_lines)
       when is_list(args) do
    add_to_atom(acc, meta, rel, raw_lines)
  end

  defp check_to_atom(acc, {{:., _dm, [:erlang, :binary_to_atom]}, meta, args}, rel, raw_lines)
       when is_list(args) do
    # Exclude Elixir's desugared interpolated atom literals (:"foo_#{bar}"),
    # which parse as :erlang.binary_to_atom/2 with a :delimiter metadata key.
    if Keyword.has_key?(meta, :delimiter) do
      acc
    else
      add_to_atom(acc, meta, rel, raw_lines)
    end
  end

  defp check_to_atom(acc, {{:., _dm, [{:__aliases__, _, [:List]}, :to_atom]}, meta, args}, rel, raw_lines)
       when is_list(args) do
    add_to_atom(acc, meta, rel, raw_lines)
  end

  defp check_to_atom(acc, _node, _rel, _raw_lines), do: acc

  defp add_to_atom(acc, meta, rel, raw_lines) do
    line = line_from_meta(meta)
    %{acc | to_atoms: [{rel, line, line_text(raw_lines, line)} | acc.to_atoms]}
  end

  # 4. sleep calls: Process.sleep/1, :timer.sleep/1
  defp check_sleep(acc, {{:., _dm, [{:__aliases__, _, [:Process]}, :sleep]}, meta, args}, rel, raw_lines)
       when is_list(args) do
    add_sleep(acc, meta, rel, raw_lines)
  end

  defp check_sleep(acc, {{:., _dm, [:timer, :sleep]}, meta, args}, rel, raw_lines)
       when is_list(args) do
    add_sleep(acc, meta, rel, raw_lines)
  end

  defp check_sleep(acc, _node, _rel, _raw_lines), do: acc

  defp add_sleep(acc, meta, rel, raw_lines) do
    line = line_from_meta(meta)
    %{acc | sleeps: [{rel, line, line_text(raw_lines, line)} | acc.sleeps]}
  end

  # 5. :ets.new/2 heir coverage (literal {:heir, ...} / heir: OR 1-hop local binding in same def/defp)
  defp check_ets_new(acc, {{:., _dm, [:ets, :new]}, meta, [_name, opts_ast]}, rel, raw_lines, fn_bindings) do
    line = line_from_meta(meta)
    has_heir? = ets_opts_has_heir?(opts_ast, fn_bindings)
    %{acc | ets_calls: [{rel, line, has_heir?, line_text(raw_lines, line)} | acc.ets_calls]}
  end

  defp check_ets_new(acc, _node, _rel, _raw_lines, _fn_bindings), do: acc

  defp collect_fn_bindings(body_kw) do
    {_ast, bindings} =
      Macro.prewalk(body_kw, %{}, fn
        {:=, _meta, [{var_name, _vmeta, ctx}, rhs]} = node, acc
        when is_atom(var_name) and is_atom(ctx) ->
          if not wildcard_var?({var_name, nil, ctx}) do
            {node, Map.update(acc, var_name, [rhs], &[rhs | &1])}
          else
            {node, acc}
          end

        node, acc ->
          {node, acc}
      end)

    bindings
  end

  defp ets_opts_has_heir?(opts_ast, fn_bindings) do
    if ast_has_heir_literal?(opts_ast) do
      true
    else
      opts_ast
      |> extract_var_refs()
      |> Enum.any?(fn var_name ->
        fn_bindings
        |> Map.get(var_name, [])
        |> Enum.any?(&ast_has_heir_literal?/1)
      end)
    end
  end

  defp ast_has_heir_literal?(ast) do
    {_ast, found?} =
      Macro.prewalk(ast, false, fn
        node, true -> {node, true}
        {:{}, _meta, [:heir | _]} = node, _ -> {node, true}
        {:heir, _val} = node, _ -> {node, true}
        node, acc -> {node, acc}
      end)

    found?
  end

  defp extract_var_refs(ast) do
    {_ast, vars} =
      Macro.prewalk(ast, MapSet.new(), fn
        {name, _meta, ctx} = node, acc
        when is_atom(name) and is_atom(ctx) ->
          if name in [:__aliases__, :__block__, :{}, :%{}, :|>, :<-, :->, :=, :., :fn, :case, :if, :cond, :with, :do, :else] do
            {node, acc}
          else
            {node, MapSet.put(acc, name)}
          end

        node, acc ->
          {node, acc}
      end)

    MapSet.to_list(vars)
  end

  # 6. durability_audit: _ = :file.sync(...), _ = sync_dir(...), unlinked Agent.start(...)
  defp check_durability(acc, {:=, meta, [lhs, rhs]}, rel, raw_lines) do
    if wildcard_var?(lhs) and file_sync_call?(rhs) do
      line = line_from_meta(meta)
      hit = {rel, line, :file_sync_swallow, line_text(raw_lines, line)}
      %{acc | durability_hits: [hit | acc.durability_hits]}
    else
      acc
    end
  end

  defp check_durability(acc, {{:., _dm, [{:__aliases__, _, [:Agent]}, :start]}, meta, args}, rel, raw_lines)
       when is_list(args) do
    line = line_from_meta(meta)
    hit = {rel, line, :unlinked_agent_start, line_text(raw_lines, line)}
    %{acc | durability_hits: [hit | acc.durability_hits]}
  end

  defp check_durability(acc, _node, _rel, _raw_lines), do: acc

  defp file_sync_call?({{:., _dm, [:file, :sync]}, _meta, args}) when is_list(args), do: true
  defp file_sync_call?({:sync_dir, _meta, args}) when is_list(args), do: true
  defp file_sync_call?({{:., _dm, [_mod, :sync_dir]}, _meta, args}) when is_list(args), do: true
  defp file_sync_call?(_), do: false

  defp report_parse_errors([]), do: true

  defp report_parse_errors(errors) do
    IO.puts(:stderr, "FAIL [parse_errors]: #{length(errors)} file(s) failed Code.string_to_quoted/2")

    Enum.each(errors, fn {rel, line, reason} ->
      IO.puts(:stderr, "  #{rel}:#{line} — #{reason}")
    end)

    false
  end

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
