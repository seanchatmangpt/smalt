#!/usr/bin/env elixir
# Standalone zero-mock Chicago invariant verification script (zero Mix deps).
# Run offline from repo root: elixir scripts/verify_chicago_invariants.exs

defmodule Smalt.VerifyChicagoInvariants do
  @moduledoc false

  import Bitwise, only: [&&&: 2]

  @repo_root Path.expand("..", __DIR__)

  @agent_start_targets [
    "lib/smalt/erp/ledger.ex",
    "lib/smalt/h06/aws_ml_state.ex",
    "lib/smalt/planes/router.ex"
  ]

  @policy_rel_path "adapters/exposure_lens/generated/exposure_policy.toml"
  @safe_log_rel_path "lib/smalt/safe_log.ex"
  @cmd_rel_path "lib/smalt/cmd.ex"

  def main do
    results =
      []
      |> run_safe_log_checks()
      |> run_cmd_checks()
      |> run_exposure_policy_checks()
      |> run_agent_start_checks()
      |> run_duplicate_helper_checks()
      |> Enum.reverse()

    print_summary(results)

    if Enum.all?(results, &match?({_, _, :pass}, &1)) do
      System.halt(0)
    else
      System.halt(1)
    end
  end

  defp check(results, id, label, fun) do
    outcome =
      try do
        case fun.() do
          :ok -> :pass
          {:fail, reason} -> {:fail, reason}
          other -> {:fail, "unexpected check return: #{inspect(other)}"}
        end
      rescue
        e -> {:fail, "#{inspect(e.__struct__)}: #{Exception.message(e)}"}
      catch
        kind, reason -> {:fail, "#{kind}: #{inspect(reason)}"}
      end

    [{id, label, outcome} | results]
  end

  defp load_module_file(rel_path) do
    abs_path = Path.join(@repo_root, rel_path)

    if File.regular?(abs_path) do
      Code.require_file(abs_path)
      :ok
    else
      {:fail, "missing file: #{rel_path}"}
    end
  end

  defp run_safe_log_checks(results) do
    load_res =
      try do
        load_module_file(@safe_log_rel_path)
      rescue
        e -> {:fail, "failed to load #{@safe_log_rel_path}: #{Exception.message(e)}"}
      end

    results = check(results, "SAFE-00", "Load #{@safe_log_rel_path}", fn -> load_res end)

    if load_res != :ok do
      results
    else
      cases = [
        {"SAFE-01", "reason_class(%RuntimeError{...}) == RuntimeError (no leak)",
         %RuntimeError{message: "TOP_SECRET_PEM"}, RuntimeError, "TOP_SECRET_PEM"},
        {"SAFE-02", "reason_class({:badarg, secret, 123}) == :badarg",
         {:badarg, "secret", 123}, :badarg, "secret"},
        {"SAFE-03", "reason_class({123, secret}) == :tuple",
         {123, "secret"}, :tuple, "secret"},
        {"SAFE-04", "reason_class(%{token: sk_live}) == :map",
         %{token: "sk_live"}, :map, "sk_live"},
        {"SAFE-05", "reason_class(\"raw_jwt\") == :binary",
         "raw_jwt", :binary, "raw_jwt"},
        {"SAFE-06", "reason_class([1, 2]) == :list", [1, 2], :list, nil},
        {"SAFE-07", "reason_class(:timeout) == :timeout", :timeout, :timeout, nil},
        {"SAFE-08", "reason_class(12345) == :other", 12345, :other, nil}
      ]

      Enum.reduce(cases, results, fn {id, label, input, expected, secret}, acc ->
        check(acc, id, label, fn ->
          actual = apply(Smalt.SafeLog, :reason_class, [input])
          actual_str = inspect(actual)

          cond do
            actual !== expected ->
              {:fail, "expected #{inspect(expected)}, got #{actual_str}"}

            is_binary(secret) and String.contains?(actual_str, secret) ->
              {:fail, "red witness failed: secret leaked in #{actual_str}"}

            true ->
              :ok
          end
        end)
      end)
    end
  end

  defp run_cmd_checks(results) do
    load_res =
      try do
        load_module_file(@cmd_rel_path)
      rescue
        e -> {:fail, "failed to load #{@cmd_rel_path}: #{Exception.message(e)}"}
      end

    results = check(results, "CMD-00", "Load #{@cmd_rel_path}", fn -> load_res end)

    if load_res != :ok do
      results
    else
      results
      |> check("CMD-01", "Smalt.Cmd.run echo ok -> {\"ok\\n\", 0}", fn ->
        case apply(Smalt.Cmd, :run, ["echo", ["ok"], [], 2_000]) do
          {"ok\n", 0} -> :ok
          other -> {:fail, "expected {\"ok\\n\", 0}, got #{inspect(other)}"}
        end
      end)
      |> check("CMD-02", "Smalt.Cmd.run sleep 5 (100ms) -> {:error, :timeout}", fn ->
        case apply(Smalt.Cmd, :run, ["sleep", ["5"], [], 100]) do
          {:error, :timeout} -> :ok
          other -> {:fail, "expected {:error, :timeout}, got #{inspect(other)}"}
        end
      end)
      |> check("CMD-03", "Smalt.Cmd.run_exit sleep 5 (100ms) -> {msg, 124}", fn ->
        case apply(Smalt.Cmd, :run_exit, ["sleep", ["5"], [], 100]) do
          {msg, 124} when is_binary(msg) ->
            if msg =~ "timed out" do
              :ok
            else
              {:fail, "exit 124 message missing 'timed out': #{inspect(msg)}"}
            end

          other ->
            {:fail, "expected {msg =~ \"timed out\", 124}, got #{inspect(other)}"}
        end
      end)
    end
  end

  defp run_exposure_policy_checks(results) do
    abs_path = Path.join(@repo_root, @policy_rel_path)

    results
    |> check("POL-01", "exposure_policy.toml mode is 0o444 (read-only)", fn ->
      case File.stat(abs_path) do
        {:ok, %File.Stat{mode: mode}} ->
          perm = mode &&& 0o777

          if perm == 0o444 do
            :ok
          else
            {:fail, "expected mode 0o444, got 0o#{Integer.to_string(perm, 8)}"}
          end

        {:error, reason} ->
          {:fail, "stat failed for #{@policy_rel_path}: #{inspect(reason)}"}
      end
    end)
    |> check("POL-02", "exposure_policy.toml contains ga_eligible = false", fn ->
      with {:ok, content} <- read_file_or_fail(abs_path) do
        if String.contains?(content, "ga_eligible = false") do
          :ok
        else
          {:fail, "missing 'ga_eligible = false'"}
        end
      end
    end)
    |> check("POL-03", "exposure_policy.toml contains PHASE0_WORKSTATION", fn ->
      with {:ok, content} <- read_file_or_fail(abs_path) do
        if String.contains?(content, "PHASE0_WORKSTATION") do
          :ok
        else
          {:fail, "missing 'PHASE0_WORKSTATION'"}
        end
      end
    end)
    |> check("POL-04", "exposure_policy.toml contains 100-char ni:///sha-512; digest", fn ->
      with {:ok, content} <- read_file_or_fail(abs_path) do
        case Regex.run(~r/"(ni:\/\/\/sha-512;[A-Za-z0-9_-]{86})"/, content) do
          [_, digest] ->
            len = String.length(digest)

            if len == 100 do
              :ok
            else
              {:fail, "expected 100-char digest, got #{len} chars"}
            end

          nil ->
            {:fail, "no valid 100-char ni:///sha-512;<86 base64url chars> digest found"}
        end
      end
    end)
  end

  defp run_agent_start_checks(results) do
    @agent_start_targets
    |> Enum.with_index(1)
    |> Enum.reduce(results, fn {rel_path, idx}, acc ->
      id = "AGT-0#{idx}"
      abs_path = Path.join(@repo_root, rel_path)

      check(acc, id, "0 Agent.start( calls in #{rel_path}", fn ->
        with {:ok, content} <- read_file_or_fail(abs_path) do
          hits = find_line_matches(content, ~r/\bAgent\.start\s*\(/)

          if hits == [] do
            :ok
          else
            {:fail, "found #{length(hits)} Agent.start( call(s) at line(s): #{Enum.join(hits, ", ")}"}
          end
        end
      end)
    end)
  end

  defp run_duplicate_helper_checks(results) do
    files =
      Path.join(@repo_root, "lib/smalt/**/*.ex")
      |> Path.wildcard()
      |> Enum.sort()

    results
    |> check("DUP-01", "0 duplicate defp safe_reason_class/1 in lib/smalt/", fn ->
      scan_duplicate_def(files, ~r/^\s*defp\s+safe_reason_class\s*\(/)
    end)
    |> check("DUP-02", "0 duplicate defp cmd_with_timeout/4 in lib/smalt/", fn ->
      scan_duplicate_def(files, ~r/^\s*defp\s+cmd_with_timeout\s*\(/)
    end)
  end

  defp scan_duplicate_def([], _regex), do: {:fail, "no .ex files found under lib/smalt/"}

  defp scan_duplicate_def(files, regex) do
    hits =
      Enum.flat_map(files, fn abs_path ->
        rel_path = Path.relative_to(abs_path, @repo_root)

        case File.read(abs_path) do
          {:ok, content} ->
            content
            |> find_line_matches(regex)
            |> Enum.map(&"#{rel_path}:#{&1}")

          {:error, reason} ->
            ["#{rel_path} (read error: #{inspect(reason)})"]
        end
      end)

    if hits == [] do
      :ok
    else
      {:fail, "found #{length(hits)} hit(s): #{Enum.join(hits, ", ")}"}
    end
  end

  defp find_line_matches(content, regex) do
    content
    |> String.split("\n")
    |> Enum.with_index(1)
    |> Enum.filter(fn {line, _lineno} -> Regex.match?(regex, line) end)
    |> Enum.map(fn {_line, lineno} -> lineno end)
  end

  defp read_file_or_fail(abs_path) do
    case File.read(abs_path) do
      {:ok, content} -> {:ok, content}
      {:error, reason} -> {:fail, "failed to read #{Path.relative_to(abs_path, @repo_root)}: #{inspect(reason)}"}
    end
  end

  defp print_summary(results) do
    total = length(results)
    passed = Enum.count(results, &match?({_, _, :pass}, &1))
    failed = total - passed

    IO.puts("")
    IO.puts("Chicago Invariant Verification Summary")
    IO.puts(String.duplicate("=", 86))
    IO.puts(String.pad_trailing("ID", 9) <> String.pad_trailing("STATUS", 8) <> "CHECK")
    IO.puts(String.duplicate("-", 86))

    Enum.each(results, fn
      {id, label, :pass} ->
        IO.puts(String.pad_trailing(id, 9) <> String.pad_trailing("PASS", 8) <> label)

      {id, label, {:fail, reason}} ->
        IO.puts(String.pad_trailing(id, 9) <> String.pad_trailing("FAIL", 8) <> label)
        IO.puts(String.duplicate(" ", 17) <> "-> #{reason}")
    end)

    IO.puts(String.duplicate("=", 86))
    IO.puts("Result: #{passed}/#{total} passed, #{failed} failed")
    IO.puts("")
  end
end

Smalt.VerifyChicagoInvariants.main()
