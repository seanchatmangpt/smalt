defmodule ExposureLens.PolicyLoader do
  @moduledoc """
  Read-only loader and byte-drift verifier for `generated/exposure_policy.toml` (`0xE811`).
  """

  @default_toml Path.expand("../../generated/exposure_policy.toml", __DIR__)
  @default_ttl Path.expand("../../schema/exposure_policy.ttl", __DIR__)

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
  def compute_ttl_ni_sha512(ttl_path) do
    case System.cmd("/opt/homebrew/bin/rapper", ["-i", "turtle", "-o", "ntriples", ttl_path],
           stderr_to_stdout: false
         ) do
      {nt, 0} ->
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

      _ ->
        {:error, {0xE811, :ttl_parse_failed}}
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
            Map.put(acc, String.trim(k), parse_toml_value(String.trim(v)))

          true ->
            acc
        end
      end)

    {:ok, map}
  end

  defp parse_toml_value("true"), do: true
  defp parse_toml_value("false"), do: false

  defp parse_toml_value(<<"\"", rest::binary>>) do
    String.trim_trailing(rest, "\"")
  end

  defp parse_toml_value(<<"[", _::binary>> = list_str) do
    list_str
    |> String.trim_leading("[")
    |> String.trim_trailing("]")
    |> String.split(",", trim: true)
    |> Enum.map(&(&1 |> String.trim() |> String.trim("\"")))
  end

  defp parse_toml_value(raw) do
    case Integer.parse(raw) do
      {int, ""} -> int
      _ -> raw
    end
  end
end
