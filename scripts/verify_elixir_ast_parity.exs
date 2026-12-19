#!/usr/bin/env elixir
# Zero-dependency Elixir AST parser parity checker across lib/smalt/ and
# adapters/exposure_lens/lib/.
#
# Usage:
#   elixir scripts/verify_elixir_ast_parity.exs
#   elixir scripts/verify_elixir_ast_parity.exs --json
#
# Exits 0 only when zero parse errors occur (1 otherwise).

defmodule Smalt.VerifyElixirAstParity do
  @roots ["lib/smalt", "adapters/exposure_lens/lib"]
  @extensions [".ex", ".exs"]

  defstruct total_files: 0,
            parsed_ok: 0,
            parse_errors: [],
            ast_nodes: 0,
            modules: 0,
            defs: 0,
            defps: 0,
            handle_call: 0,
            handle_cast: 0,
            handle_info: 0,
            ets_new: 0,
            genserver: 0,
            use_genserver: 0

  @spec run([String.t()]) :: no_return()
  def run(argv) do
    json? = "--json" in argv
    repo_root = File.cwd!()

    files = collect_files(repo_root)
    started_us = System.monotonic_time(:microsecond)

    stats =
      Enum.reduce(files, %__MODULE__{total_files: length(files)}, fn abs_path, acc ->
        rel_path = Path.relative_to(abs_path, repo_root)
        check_file(abs_path, rel_path, acc)
      end)

    elapsed_ms = (System.monotonic_time(:microsecond) - started_us) / 1000.0
    errors = Enum.reverse(stats.parse_errors)
    stats = %{stats | parse_errors: errors}

    if json? do
      IO.puts(encode_json(stats, elapsed_ms))
    else
      print_report(stats, elapsed_ms)
    end

    if errors == [] do
      System.halt(0)
    else
      System.halt(1)
    end
  end

  defp collect_files(repo_root) do
    @roots
    |> Enum.flat_map(fn rel_root ->
      root = Path.join(repo_root, rel_root)

      if File.dir?(root) do
        walk_dir(root)
      else
        []
      end
    end)
    |> Enum.sort()
  end

  defp walk_dir(dir) do
    case File.ls(dir) do
      {:ok, entries} ->
        Enum.flat_map(entries, fn entry ->
          path = Path.join(dir, entry)

          cond do
            File.dir?(path) ->
              walk_dir(path)

            Path.extname(entry) in @extensions ->
              [path]

            true ->
              []
          end
        end)

      {:error, _} ->
        []
    end
  end

  defp check_file(abs_path, rel_path, acc) do
    case File.read(abs_path) do
      {:ok, content} ->
        case Code.string_to_quoted(content,
               file: rel_path,
               columns: true,
               token_metadata: true
             ) do
          {:ok, ast} ->
            file_counts = walk_ast(ast)

            %{
              acc
              | parsed_ok: acc.parsed_ok + 1,
                ast_nodes: acc.ast_nodes + file_counts.ast_nodes,
                modules: acc.modules + file_counts.modules,
                defs: acc.defs + file_counts.defs,
                defps: acc.defps + file_counts.defps,
                handle_call: acc.handle_call + file_counts.handle_call,
                handle_cast: acc.handle_cast + file_counts.handle_cast,
                handle_info: acc.handle_info + file_counts.handle_info,
                ets_new: acc.ets_new + file_counts.ets_new,
                genserver: acc.genserver + file_counts.genserver,
                use_genserver: acc.use_genserver + file_counts.use_genserver
            }

          {:error, reason} ->
            error_entry = format_parse_error(rel_path, reason)
            %{acc | parse_errors: [error_entry | acc.parse_errors]}
        end

      {:error, posix} ->
        error_entry = %{file: rel_path, line: 0, message: "file read error: #{posix}"}
        %{acc | parse_errors: [error_entry | acc.parse_errors]}
    end
  end

  defp walk_ast(ast) do
    init = %{
      ast_nodes: 0,
      modules: 0,
      defs: 0,
      defps: 0,
      handle_call: 0,
      handle_cast: 0,
      handle_info: 0,
      ets_new: 0,
      genserver: 0,
      use_genserver: 0
    }

    {_ast, counts} =
      Macro.prewalk(ast, init, fn node, c ->
        c = %{c | ast_nodes: c.ast_nodes + 1}

        c =
          case node do
            {:defmodule, _meta, [_alias, _body]} ->
              %{c | modules: c.modules + 1}

            {:def, _meta, [head | _] = args} when length(args) in [1, 2] ->
              c
              |> Map.update!(:defs, &(&1 + 1))
              |> count_callback_head(head)

            {:defp, _meta, [head | _] = args} when length(args) in [1, 2] ->
              c
              |> Map.update!(:defps, &(&1 + 1))
              |> count_callback_head(head)

            {{:., _dot_meta, [:ets, :new]}, _call_meta, args} when is_list(args) ->
              %{c | ets_new: c.ets_new + 1}

            {:use, _meta, [{:__aliases__, _, [:GenServer]} | _]} ->
              %{c | use_genserver: c.use_genserver + 1}

            {:__aliases__, _meta, [:GenServer]} ->
              %{c | genserver: c.genserver + 1}

            _ ->
              c
          end

        {node, c}
      end)

    counts
  end

  defp count_callback_head(counts, {:when, _meta, [inner | _]}),
    do: count_callback_head(counts, inner)

  defp count_callback_head(counts, {:handle_call, _meta, args}) when is_list(args),
    do: %{counts | handle_call: counts.handle_call + 1}

  defp count_callback_head(counts, {:handle_cast, _meta, args}) when is_list(args),
    do: %{counts | handle_cast: counts.handle_cast + 1}

  defp count_callback_head(counts, {:handle_info, _meta, args}) when is_list(args),
    do: %{counts | handle_info: counts.handle_info + 1}

  defp count_callback_head(counts, _), do: counts

  defp format_parse_error(file, {meta, message, token}) do
    line =
      cond do
        is_list(meta) -> Keyword.get(meta, :line, 0)
        is_integer(meta) -> meta
        true -> 0
      end

    msg_str =
      case message do
        {prefix, suffix} ->
          "#{to_string_safe(prefix)}#{to_string_safe(token)}#{to_string_safe(suffix)}"

        other ->
          "#{to_string_safe(other)}#{to_string_safe(token)}"
      end
      |> String.trim()

    %{file: file, line: line, message: msg_str}
  end

  defp format_parse_error(file, other) do
    %{file: file, line: 0, message: inspect(other)}
  end

  defp to_string_safe(val) when is_binary(val), do: val
  defp to_string_safe(val) when is_list(val), do: IO.iodata_to_binary(val)
  defp to_string_safe(nil), do: ""
  defp to_string_safe(val), do: to_string(val)

  defp print_report(stats, elapsed_ms) do
    error_count = length(stats.parse_errors)

    IO.puts("Elixir AST Parity Check")
    IO.puts("=======================")
    IO.puts("Roots:          #{Enum.join(@roots, ", ")}")
    IO.puts("Total files:    #{stats.total_files}")
    IO.puts("Parsed OK:      #{stats.parsed_ok}")
    IO.puts("Parse errors:   #{error_count}")
    IO.puts("AST nodes:      #{stats.ast_nodes}")
    IO.puts("Modules:        #{stats.modules}")
    IO.puts("def:            #{stats.defs}")
    IO.puts("defp:           #{stats.defps}")
    IO.puts("handle_call:    #{stats.handle_call}")
    IO.puts("handle_cast:    #{stats.handle_cast}")
    IO.puts("handle_info:    #{stats.handle_info}")
    IO.puts(":ets.new:       #{stats.ets_new}")
    IO.puts("GenServer:      #{stats.genserver}")
    IO.puts("use GenServer:  #{stats.use_genserver}")
    IO.puts("Elapsed (ms):   #{Float.round(elapsed_ms, 2)}")

    if error_count > 0 do
      IO.puts("\nErrors:")

      Enum.each(stats.parse_errors, fn err ->
        IO.puts("  #{err.file}:#{err.line}:#{err.message}")
      end)
    end
  end

  defp encode_json(stats, elapsed_ms) do
    errors_json =
      stats.parse_errors
      |> Enum.map(fn err ->
        ~s({"file":#{json_str(err.file)},"line":#{err.line},"message":#{json_str(err.message)}})
      end)
      |> Enum.join(",")

    roots_json = @roots |> Enum.map(&json_str/1) |> Enum.join(",")

    """
    {
      "roots": [#{roots_json}],
      "total_files": #{stats.total_files},
      "parsed_ok": #{stats.parsed_ok},
      "parse_error_count": #{length(stats.parse_errors)},
      "parse_errors": [#{errors_json}],
      "ast_nodes": #{stats.ast_nodes},
      "modules": #{stats.modules},
      "def": #{stats.defs},
      "defp": #{stats.defps},
      "handle_call": #{stats.handle_call},
      "handle_cast": #{stats.handle_cast},
      "handle_info": #{stats.handle_info},
      "ets_new": #{stats.ets_new},
      "genserver": #{stats.genserver},
      "use_genserver": #{stats.use_genserver},
      "elapsed_ms": #{Float.round(elapsed_ms, 2)}
    }
    """
    |> String.trim()
  end

  defp json_str(s) do
    escaped =
      s
      |> String.replace("\\", "\\\\")
      |> String.replace("\"", "\\\"")
      |> String.replace("\n", "\\n")
      |> String.replace("\r", "\\r")
      |> String.replace("\t", "\\t")

    ~s("#{escaped}")
  end
end

Smalt.VerifyElixirAstParity.run(System.argv())
