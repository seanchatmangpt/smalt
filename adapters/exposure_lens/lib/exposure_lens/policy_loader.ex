defmodule ExposureLens.PolicyLoader do
  @moduledoc """
  Read-only loader and byte-drift verifier for `generated/exposure_policy.toml` (`0xE811`).
  """

  @default_toml Path.expand("../../generated/exposure_policy.toml", __DIR__)
  @default_ttl Path.expand("../../schema/exposure_policy.ttl", __DIR__)
  @rapper_timeout_ms 30_000

  @spec load_and_verify(Path.t(), Path.t()) ::
          {:ok, map()} | {:error, {non_neg_integer(), atom()}}
  def load_and_verify(toml_path \\ @default_toml, ttl_path \\ @default_ttl) do
    with {:ok, raw_toml} <- read_file(toml_path),
         {:ok, parsed} <- parse_flat_toml(raw_toml),
         {:ok, expected_digest} <- compute_ttl_ni_sha512(ttl_path),
         :ok <- verify_seal(parsed, expected_digest) do
      {:ok, parsed}
    end
  end

  @spec verify_toml_digest(String.t(), String.t()) :: :ok | {:error, {non_neg_integer(), atom()}}
  def verify_toml_digest(expected_sha512, observed_sha512) do
    if is_binary(expected_sha512) and expected_sha512 == observed_sha512 do
      :ok
    else
      {:error, {0xE811, :policy_toml_drift}}
    end
  end

  @spec compute_ttl_ni_sha512(Path.t()) ::
          {:ok, String.t()} | {:error, {non_neg_integer(), atom()}}
  def compute_ttl_ni_sha512(ttl_path) when is_binary(ttl_path) do
    with {:ok, rapper_bin} <- find_rapper() do
      run_rapper(rapper_bin, ttl_path)
    end
  end

  def compute_ttl_ni_sha512(_), do: {:error, {0xE811, :ttl_parse_failed}}

  defp find_rapper do
    cond do
      File.exists?("/opt/homebrew/bin/rapper") ->
        {:ok, "/opt/homebrew/bin/rapper"}

      bin = System.find_executable("rapper") ->
        {:ok, bin}

      true ->
        {:error, {0xE811, :ttl_parse_failed}}
    end
  end

  defp run_rapper(rapper_bin, ttl_path) do
    case run_cmd_bounded(
           rapper_bin,
           ["-i", "turtle", "-o", "ntriples", ttl_path],
           @rapper_timeout_ms
         ) do
      {:ok, {nt, 0}} ->
        sorted =
          nt
          |> String.split("\n", trim: true)
          |> Enum.sort(:asc)
          |> Enum.uniq()
          |> Enum.join("\n")
          |> Kernel.<>("\n")

        b64url =
          :crypto.hash(:sha512, sorted)
          |> Base.url_encode64(padding: false)

        digest = "ni:///sha-512;" <> b64url

        if byte_size(digest) == 100 do
          {:ok, digest}
        else
          {:error, {0xE882, :invalid_ni_sha512_length}}
        end

      {:error, :rapper_timeout} ->
        {:error, {0xE811, :rapper_timeout}}

      _ ->
        {:error, {0xE811, :ttl_parse_failed}}
    end
  end

  defp run_cmd_bounded(bin, args, timeout_ms) do
    caller = self()
    ref = make_ref()

    {pid, mon} =
      spawn_monitor(fn ->
        result =
          try do
            {:ok, System.cmd(bin, args, stderr_to_stdout: false)}
          rescue
            e -> {:error, e}
          end

        send(caller, {ref, result})
      end)

    receive do
      {^ref, result} ->
        Process.demonitor(mon, [:flush])
        result

      {:DOWN, ^mon, :process, ^pid, _reason} ->
        {:error, :rapper_crashed}
    after
      timeout_ms ->
        Process.exit(pid, :kill)
        Process.demonitor(mon, [:flush])

        receive do
          {^ref, _} -> :ok
        after
          0 -> :ok
        end

        {:error, :rapper_timeout}
    end
  end

  defp read_file(path) do
    case File.read(path) do
      {:ok, bytes} -> {:ok, bytes}
      {:error, _} -> {:error, {0xE811, :policy_toml_missing}}
    end
  end

  defp verify_seal(parsed, expected_digest) do
    cond do
      Map.get(parsed, "dcat_enabled") != false ->
        {:error, {0xE881, :dcat_must_be_false}}

      Map.get(parsed, "blank_nodes") != 0 ->
        {:error, {0xE880, :blank_nodes_detected}}

      Map.get(parsed, "private_http_iris") != 0 ->
        {:error, {0xE881, :private_http_iris_detected}}

      Map.get(parsed, "source_graph_sha512") != expected_digest ->
        {:error, {0xE811, :policy_toml_drift}}

      true ->
        :ok
    end
  end

  defp parse_flat_toml(raw) do
    map =
      raw
      |> String.split("\n")
      |> Enum.reduce(%{}, fn line, acc ->
        trimmed = String.trim(line)

        cond do
          trimmed == "" or String.starts_with?(trimmed, "#") or String.starts_with?(trimmed, "[") ->
            acc

          String.contains?(trimmed, "=") ->
            [k, v] = String.split(trimmed, "=", parts: 2)
            key = String.trim(k)

            if key == "" do
              acc
            else
              val = v |> strip_inline_comment() |> String.trim()
              Map.put(acc, key, parse_toml_value(val))
            end

          true ->
            acc
        end
      end)

    {:ok, map}
  end

  defp strip_inline_comment(binary), do: do_strip_comment(binary, false, false, [])

  defp do_strip_comment(<<>>, _in_quote, _escaped, acc),
    do: acc |> Enum.reverse() |> IO.iodata_to_binary()

  defp do_strip_comment(<<"\\", c::utf8, rest::binary>>, true, false, acc),
    do: do_strip_comment(rest, true, false, [<<c::utf8>>, "\\" | acc])

  defp do_strip_comment(<<"\"", rest::binary>>, in_quote, false, acc),
    do: do_strip_comment(rest, not in_quote, false, ["\"" | acc])

  defp do_strip_comment(<<"#", _::binary>>, false, false, acc),
    do: acc |> Enum.reverse() |> IO.iodata_to_binary()

  defp do_strip_comment(<<c::utf8, rest::binary>>, in_quote, _escaped, acc),
    do: do_strip_comment(rest, in_quote, false, [<<c::utf8>> | acc])

  defp parse_toml_value("true"), do: true
  defp parse_toml_value("false"), do: false

  defp parse_toml_value(<<"\"", rest::binary>>) do
    parse_quoted_string(rest, [])
  end

  defp parse_toml_value(<<"[", _::binary>> = list_str) do
    inner =
      list_str
      |> String.trim_leading("[")
      |> String.trim_trailing("]")

    inner
    |> split_toml_list()
    |> Enum.map(&(&1 |> String.trim() |> parse_toml_value()))
  end

  defp parse_toml_value(raw) do
    case Integer.parse(raw) do
      {int, ""} -> int
      _ -> raw
    end
  end

  defp parse_quoted_string(<<"\"">>, acc),
    do: acc |> Enum.reverse() |> IO.iodata_to_binary()

  defp parse_quoted_string(<<"\\\"", rest::binary>>, acc),
    do: parse_quoted_string(rest, ["\"" | acc])

  defp parse_quoted_string(<<"\\\\", rest::binary>>, acc),
    do: parse_quoted_string(rest, ["\\" | acc])

  defp parse_quoted_string(<<c::utf8, rest::binary>>, acc),
    do: parse_quoted_string(rest, [<<c::utf8>> | acc])

  defp parse_quoted_string(<<>>, acc),
    do: "\"" <> (acc |> Enum.reverse() |> IO.iodata_to_binary())

  defp split_toml_list(""), do: []
  defp split_toml_list(str), do: do_split_list(str, false, [], [])

  defp do_split_list(<<>>, _in_quote, cur, acc) do
    item = cur |> Enum.reverse() |> IO.iodata_to_binary()
    parts = [item | acc] |> Enum.reverse()
    Enum.reject(parts, &(String.trim(&1) == ""))
  end

  defp do_split_list(<<"\\", c::utf8, rest::binary>>, true, cur, acc),
    do: do_split_list(rest, true, [<<c::utf8>>, "\\" | cur], acc)

  defp do_split_list(<<"\"", rest::binary>>, in_quote, cur, acc),
    do: do_split_list(rest, not in_quote, ["\"" | cur], acc)

  defp do_split_list(<<",", rest::binary>>, false, cur, acc) do
    item = cur |> Enum.reverse() |> IO.iodata_to_binary()
    do_split_list(rest, false, [], [item | acc])
  end

  defp do_split_list(<<c::utf8, rest::binary>>, in_quote, cur, acc),
    do: do_split_list(rest, in_quote, [<<c::utf8>> | cur], acc)
end
