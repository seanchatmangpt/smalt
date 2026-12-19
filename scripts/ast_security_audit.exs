#!/usr/bin/env elixir

defmodule AstSecurityAudit do
  @moduledoc """
  Standalone zero-dep Elixir AST security, durability, and OTP auditor.

  Scans `lib/smalt/` and `adapters/exposure_lens/lib/` using
  `Code.string_to_quoted/2` and `Macro.prewalk/3`.

  Rules:
    * AST-SEC-001: `Logger.*` interpolating `inspect(var)` with sensitive variable names
      (`body`, `token`, `secret`, `password`, `pem`, `der`, `credential`).
    * AST-DUR-001: `:file.open(dir, opts)` missing `:directory` inside any `*sync_dir*` function.
    * AST-DUR-002: `File.rename` / `:file.rename` in a function with no `:file.sync`,
      `*sync_dir*`, or `*atomic_write*` helper call.
    * AST-OTP-001: `handle_call` / `handle_info` calling `_ = Process.monitor(...)`.
    * AST-WAIT-001: `GenServer.call(..., :infinity)`, `:global.trans(..., :infinity)`,
      or `:gen_tcp.accept/1`.

  Options:
    * `--json`   Emit machine-readable JSON to stdout.
    * `--strict` Exit with status 1 if any findings (or parse errors) are reported.
  """

  @default_dirs ["lib/smalt", "adapters/exposure_lens/lib"]

  @logger_funs [
    :debug,
    :info,
    :notice,
    :warning,
    :warn,
    :error,
    :critical,
    :alert,
    :emergency,
    :log
  ]

  @sensitive_tokens MapSet.new([
                      "body",
                      "token",
                      "tokens",
                      "secret",
                      "secrets",
                      "password",
                      "passwords",
                      "passwd",
                      "pwd",
                      "pem",
                      "der",
                      "credential",
                      "credentials"
                    ])

  def main(args) do
    json? = "--json" in args
    strict? = "--strict" in args

    dirs =
      args
      |> Enum.reject(&String.starts_with?(&1, "--"))
      |> case do
        [] -> @default_dirs
        custom -> custom
      end

    files =
      dirs
      |> Enum.flat_map(fn dir ->
        if File.dir?(dir) do
          Path.wildcard(Path.join(dir, "**/*.ex"))
        else
          []
        end
      end)
      |> Enum.sort()

    {findings, parse_errors} =
      Enum.reduce(files, {[], []}, fn file, {acc_findings, acc_errors} ->
        case audit_file(file) do
          {:ok, file_findings} -> {acc_findings ++ file_findings, acc_errors}
          {:error, err} -> {acc_findings, [err | acc_errors]}
        end
      end)

    parse_errors = Enum.reverse(parse_errors)
    findings = Enum.sort_by(findings, fn f -> {f.rule, f.file, f.line} end)

    if json? do
      IO.puts(encode_json(files, findings, parse_errors))
    else
      print_report(files, findings, parse_errors)
    end

    if strict? and (findings != [] or parse_errors != []) do
      System.halt(1)
    else
      System.halt(0)
    end
  end

  def audit_file(file) do
    source = File.read!(file)

    case Code.string_to_quoted(source, file: file, lines: true, columns: true, emit_warnings: false) do
      {:ok, ast} ->
        findings =
          []
          |> Kernel.++(check_sec_001(ast, file))
          |> Kernel.++(check_dur_001(ast, file))
          |> Kernel.++(check_dur_002(ast, file))
          |> Kernel.++(check_otp_001(ast, file))
          |> Kernel.++(check_wait_001(ast, file))

        {:ok, findings}

      {:error, {meta, message, token}} ->
        line = extract_line(meta)
        {:error, %{file: file, line: line, message: "#{format_error_msg(message)}#{token}"}}
    end
  end

  # AST-SEC-001: Logger.* interpolating inspect(var) with sensitive variable names
  defp check_sec_001(ast, file) do
    {_, findings} =
      Macro.prewalk(ast, [], fn
        {{:., meta, [{:__aliases__, _, [:Logger]}, fun]}, _, args} = node, acc
        when fun in @logger_funs ->
          hits =
            args
            |> find_interpolated_inspects()
            |> Enum.flat_map(fn {inspect_meta, first_arg} ->
              matched = find_sensitive_names(first_arg)

              if matched != [] do
                line = extract_line(inspect_meta, extract_line(meta))

                [
                  %{
                    rule: "AST-SEC-001",
                    file: file,
                    line: line,
                    message:
                      "Logger.#{fun} interpolates inspect(...) with sensitive identifier(s): #{Enum.join(matched, ", ")}"
                  }
                ]
              else
                []
              end
            end)

          {node, hits ++ acc}

        node, acc ->
          {node, acc}
      end)

    Enum.uniq_by(findings, fn f -> {f.rule, f.file, f.line, f.message} end)
  end

  defp find_interpolated_inspects(args) do
    {_, found} =
      Macro.prewalk(args, [], fn
        {:<<>>, _, parts} = node, acc when is_list(parts) ->
          hits =
            Enum.flat_map(parts, fn
              {:"::", _, [{{:., _, [Kernel, :to_string]}, _, [expr]}, {:binary, _, _}]} ->
                extract_inspect_calls(expr)

              part ->
                if is_tuple(part) do
                  extract_inspect_calls(part)
                else
                  []
                end
            end)

          {node, hits ++ acc}

        node, acc ->
          {node, acc}
      end)

    found
  end

  defp extract_inspect_calls(expr) do
    {_, calls} =
      Macro.prewalk(expr, [], fn
        {:inspect, meta, [first | _]} = node, acc ->
          {node, [{meta, first} | acc]}

        {{:., meta, [{:__aliases__, _, [:Kernel]}, :inspect]}, _, [first | _]} = node, acc ->
          {node, [{meta, first} | acc]}

        {{:., meta, [Kernel, :inspect]}, _, [first | _]} = node, acc ->
          {node, [{meta, first} | acc]}

        node, acc ->
          {node, acc}
      end)

    calls
  end

  defp find_sensitive_names(expr) do
    {_, names} =
      Macro.prewalk(expr, MapSet.new(), fn
        # Dot access like resp.body or conn.req_body
        {{:., _, [_target, field]}, _, []} = node, acc when is_atom(field) ->
          {node, maybe_add_sensitive(acc, field)}

        # Bracket access with atom key like opts[:token]
        {{:., _, [Access, :get]}, _, [_target, key]} = node, acc when is_atom(key) ->
          {node, maybe_add_sensitive(acc, key)}

        # Local variable like body, api_token, cert_der
        {name, _, ctx} = node, acc
        when is_atom(name) and is_atom(ctx) and
               name not in [:__aliases__, :__MODULE__, :__ENV__, :__DIR__] ->
          {node, maybe_add_sensitive(acc, name)}

        node, acc ->
          {node, acc}
      end)

    names |> MapSet.to_list() |> Enum.sort()
  end

  defp maybe_add_sensitive(acc, atom) do
    str = Atom.to_string(atom)

    if sensitive_identifier?(str) do
      MapSet.put(acc, str)
    else
      acc
    end
  end

  defp sensitive_identifier?(str) do
    str
    |> String.replace(~r/([a-z0-9])([A-Z])/, "\\1_\\2")
    |> String.downcase()
    |> String.split(~r/[^a-z0-9]+/, trim: true)
    |> Enum.any?(&MapSet.member?(@sensitive_tokens, &1))
  end

  # AST-DUR-001: :file.open(dir, opts) missing :directory inside any *sync_dir* function
  defp check_dur_001(ast, file) do
    ast
    |> collect_functions()
    |> Enum.flat_map(fn {fn_name, _arity, _fn_meta, body} ->
      if String.contains?(Atom.to_string(fn_name), "sync_dir") do
        {_, hits} =
          Macro.prewalk(body, [], fn
            {{:., meta, [:file, :open]}, _, [_dir, opts]} = node, acc ->
              if contains_atom?(opts, :directory) do
                {node, acc}
              else
                finding = %{
                  rule: "AST-DUR-001",
                  file: file,
                  line: extract_line(meta),
                  message:
                    ":file.open/2 inside #{fn_name} is missing :directory option in #{Macro.to_string(opts)}"
                }

                {node, [finding | acc]}
              end

            node, acc ->
              {node, acc}
          end)

        hits
      else
        []
      end
    end)
  end

  # AST-DUR-002: File.rename / :file.rename in a function with no :file.sync / sync_dir / atomic_write helper call
  defp check_dur_002(ast, file) do
    ast
    |> collect_functions()
    |> Enum.flat_map(fn {fn_name, arity, _fn_meta, body} ->
      renames = find_rename_calls(body)

      if renames != [] and not has_sync_helper?(body) do
        Enum.map(renames, fn {meta, call_name} ->
          %{
            rule: "AST-DUR-002",
            file: file,
            line: extract_line(meta),
            message:
              "#{call_name} in #{fn_name}/#{arity} has no :file.sync, sync_dir, or atomic_write helper call in the same function"
          }
        end)
      else
        []
      end
    end)
  end

  defp find_rename_calls(body) do
    {_, calls} =
      Macro.prewalk(body, [], fn
        {{:., meta, [{:__aliases__, _, [:File]}, fun]}, _, args} = node, acc
        when fun in [:rename, :rename!] and is_list(args) ->
          {node, [{meta, "File.#{fun}/#{length(args)}"} | acc]}

        {{:., meta, [:file, :rename]}, _, args} = node, acc when is_list(args) ->
          {node, [{meta, ":file.rename/#{length(args)}"} | acc]}

        node, acc ->
          {node, acc}
      end)

    calls
  end

  defp has_sync_helper?(body) do
    {_, found?} =
      Macro.prewalk(body, false, fn
        node, true ->
          {node, true}

        {{:., _, [:file, fun]}, _, _} = node, _acc when fun in [:sync, :datasync] ->
          {node, true}

        {{:., _, [_mod, fun]}, _, args} = node, _acc when is_atom(fun) and is_list(args) ->
          name = Atom.to_string(fun)
          {node, String.contains?(name, "sync_dir") or String.contains?(name, "atomic_write")}

        {fun, _, args} = node, _acc when is_atom(fun) and is_list(args) ->
          name = Atom.to_string(fun)
          {node, String.contains?(name, "sync_dir") or String.contains?(name, "atomic_write")}

        node, acc ->
          {node, acc}
      end)

    found?
  end

  # AST-OTP-001: handle_call / handle_info calling _ = Process.monitor(...)
  defp check_otp_001(ast, file) do
    ast
    |> collect_functions()
    |> Enum.flat_map(fn {fn_name, arity, _fn_meta, body} ->
      if fn_name in [:handle_call, :handle_info] do
        {_, hits} =
          Macro.prewalk(body, [], fn
            {:=, meta, [{:_, _, ctx}, {{:., _, [{:__aliases__, _, [:Process]}, :monitor]}, _, _}]} =
                node,
            acc
            when is_atom(ctx) ->
              finding = %{
                rule: "AST-OTP-001",
                file: file,
                line: extract_line(meta),
                message:
                  "#{fn_name}/#{arity} discards monitor ref with `_ = Process.monitor(...)`"
              }

              {node, [finding | acc]}

            node, acc ->
              {node, acc}
          end)

        hits
      else
        []
      end
    end)
  end

  # AST-WAIT-001: GenServer.call(..., :infinity), :global.trans(..., :infinity), or :gen_tcp.accept/1
  defp check_wait_001(ast, file) do
    {_, hits} =
      Macro.prewalk(ast, [], fn
        {{:., meta, [{:__aliases__, _, [:GenServer]}, :call]}, _, [_server, _msg, :infinity]} =
            node,
        acc ->
          finding = %{
            rule: "AST-WAIT-001",
            file: file,
            line: extract_line(meta),
            message: "GenServer.call/3 uses :infinity timeout"
          }

          {node, [finding | acc]}

        {{:., meta, [:global, :trans]}, _, [_id, _fun, _nodes, :infinity]} = node, acc ->
          finding = %{
            rule: "AST-WAIT-001",
            file: file,
            line: extract_line(meta),
            message: ":global.trans/4 uses :infinity retries"
          }

          {node, [finding | acc]}

        {{:., meta, [:global, :trans]}, _, [_id, _fun, :infinity]} = node, acc ->
          finding = %{
            rule: "AST-WAIT-001",
            file: file,
            line: extract_line(meta),
            message: ":global.trans/3 uses :infinity retries"
          }

          {node, [finding | acc]}

        {{:., meta, [:gen_tcp, :accept]}, _, [_socket]} = node, acc ->
          finding = %{
            rule: "AST-WAIT-001",
            file: file,
            line: extract_line(meta),
            message: ":gen_tcp.accept/1 has no timeout"
          }

          {node, [finding | acc]}

        node, acc ->
          {node, acc}
      end)

    hits
  end

  # Helpers
  defp collect_functions(ast) do
    {_, fns} =
      Macro.prewalk(ast, [], fn
        {kind, fn_meta, [head, body]} = node, acc when kind in [:def, :defp] ->
          case extract_fn_head(head) do
            {name, arity} -> {node, [{name, arity, fn_meta, body} | acc]}
            nil -> {node, acc}
          end

        node, acc ->
          {node, acc}
      end)

    Enum.reverse(fns)
  end

  defp extract_fn_head({:when, _, [inner, _guard]}), do: extract_fn_head(inner)

  defp extract_fn_head({name, _, args}) when is_atom(name) and is_list(args) do
    {name, length(args)}
  end

  defp extract_fn_head({name, _, ctx}) when is_atom(name) and is_atom(ctx) do
    {name, 0}
  end

  defp extract_fn_head(_), do: nil

  defp contains_atom?(ast, target) do
    {_, found?} =
      Macro.prewalk(ast, false, fn
        node, true -> {node, true}
        ^target, _ -> {target, true}
        node, acc -> {node, acc}
      end)

    found?
  end

  defp extract_line(meta, default \\ 0) do
    if is_list(meta), do: Keyword.get(meta, :line, default), else: default
  end

  defp format_error_msg(msg) when is_binary(msg), do: msg
  defp format_error_msg(msg) when is_list(msg), do: IO.iodata_to_binary(msg)
  defp format_error_msg({prefix, suffix}), do: "#{format_error_msg(prefix)}#{format_error_msg(suffix)}"
  defp format_error_msg(msg), do: inspect(msg)

  defp print_report(files, findings, parse_errors) do
    by_rule = Enum.frequencies_by(findings, & &1.rule)
    rules = ["AST-SEC-001", "AST-DUR-001", "AST-DUR-002", "AST-OTP-001", "AST-WAIT-001"]

    IO.puts("AST Security / Durability / OTP Audit")
    IO.puts("Files scanned: #{length(files)}")
    IO.puts("Parse errors:  #{length(parse_errors)}")
    IO.puts("Findings:      #{length(findings)}")
    IO.puts("")
    IO.puts("Summary by rule:")

    Enum.each(rules, fn rule ->
      count = Map.get(by_rule, rule, 0)
      IO.puts("  #{rule}: #{count}")
    end)

    if parse_errors != [] do
      IO.puts("")
      IO.puts("Parse errors:")

      Enum.each(parse_errors, fn err ->
        IO.puts("  #{err.file}:#{err.line}: #{err.message}")
      end)
    end

    if findings != [] do
      IO.puts("")
      IO.puts("Findings:")

      Enum.each(findings, fn f ->
        IO.puts("  [#{f.rule}] #{f.file}:#{f.line} - #{f.message}")
      end)
    end
  end

  defp encode_json(files, findings, parse_errors) do
    by_rule = Enum.frequencies_by(findings, & &1.rule)
    rules = ["AST-SEC-001", "AST-DUR-001", "AST-DUR-002", "AST-OTP-001", "AST-WAIT-001"]

    summary_pairs =
      Enum.map_join(rules, ", ", fn rule ->
        ~s("#{rule}": #{Map.get(by_rule, rule, 0)})
      end)

    findings_json =
      Enum.map_join(findings, ",\n    ", fn f ->
        ~s({"rule": #{json_string(f.rule)}, "file": #{json_string(f.file)}, "line": #{f.line}, "message": #{json_string(f.message)}})
      end)

    errors_json =
      Enum.map_join(parse_errors, ",\n    ", fn e ->
        ~s({"file": #{json_string(e.file)}, "line": #{e.line}, "message": #{json_string(e.message)}})
      end)

    """
    {
      "files_scanned": #{length(files)},
      "parse_errors_count": #{length(parse_errors)},
      "findings_count": #{length(findings)},
      "summary": {#{summary_pairs}},
      "parse_errors": [#{if parse_errors == [], do: "", else: "\n    #{errors_json}\n  "}],
      "findings": [#{if findings == [], do: "", else: "\n    #{findings_json}\n  "}]
    }
    """
    |> String.trim()
  end

  defp json_string(str) do
    escaped =
      str
      |> String.replace("\\", "\\\\")
      |> String.replace("\"", "\\\"")
      |> String.replace("\n", "\\n")
      |> String.replace("\r", "\\r")
      |> String.replace("\t", "\\t")

    ~s("#{escaped}")
  end
end

AstSecurityAudit.main(System.argv())
