defmodule ExposureLens.DisclosureSealer do
  @moduledoc """
  Cross-channel `source_graph_sha512` lock (`0xEA07`) and `G_VAULT` secret redaction (`0xE549`).
  """

  alias ExposureLens.WireCodec

  @vault_keys [:raw_private_key, :api_secret, :hsm_pin, :session_token, :vault_secret]
  @vault_key_strings Enum.map(@vault_keys, &Atom.to_string/1)

  @doc "Return honest Phase 0 standing fields for sealed disclosure summaries and bundles."
  @spec standing_fields() :: %{
          ga_eligible: false,
          key_custody_level: :PHASE0_WORKSTATION,
          crypto_profile_oid: String.t()
        }
  def standing_fields do
    %{
      ga_eligible: false,
      key_custody_level: :PHASE0_WORKSTATION,
      crypto_profile_oid: ExposureLens.profile_eu_nato_oid()
    }
  end

  @doc "Ensure board, earnings, and filing outputs share one canonical `source_graph_sha512`."
  @spec verify_cross_channel_lock([map()]) ::
          {:ok, String.t()} | {:error, {non_neg_integer(), atom()}}
  def verify_cross_channel_lock([]), do: {:error, {0xEA07, :empty_channel_list}}

  def verify_cross_channel_lock(channels) when is_list(channels) do
    digests =
      Enum.map(channels, fn
        c when is_map(c) -> Map.get(c, :source_graph_sha512)
        _ -> nil
      end)

    cond do
      Enum.any?(digests, &(WireCodec.validate_ni_sha512(&1) != :ok)) ->
        {:error, {0xE882, :invalid_channel_digest}}

      length(Enum.uniq(digests)) != 1 ->
        {:error, {0xEA07, :cross_channel_digest_mismatch}}

      true ->
        {:ok, hd(digests)}
    end
  end

  def verify_cross_channel_lock(_), do: {:error, {0xEA07, :invalid_channel_list}}

  @doc "Refuse payloads leaking `G_VAULT` secret keys (`0xE549`)."
  @spec verify_no_vault_leak(map()) :: :ok | {:error, {non_neg_integer(), atom()}}
  def verify_no_vault_leak(payload) when is_map(payload) do
    if has_vault_leak?(payload) do
      {:error, {0xE549, :g_vault_leak_detected}}
    else
      :ok
    end
  end

  def verify_no_vault_leak(_), do: {:error, {0xE549, :invalid_disclosure_payload}}

  defp has_vault_leak?(map) when is_map(map) do
    Enum.any?(map, fn {k, v} -> vault_key?(k) or has_vault_leak?(v) end)
  end

  defp has_vault_leak?(list) when is_list(list) do
    Enum.any?(list, &has_vault_leak?/1)
  end

  defp has_vault_leak?(tuple) when is_tuple(tuple) do
    tuple |> Tuple.to_list() |> Enum.any?(&has_vault_leak?/1)
  end

  defp has_vault_leak?(_), do: false

  defp vault_key?(k) when is_atom(k), do: k in @vault_keys
  defp vault_key?(k) when is_binary(k), do: String.trim(k) in @vault_key_strings
  defp vault_key?(_), do: false
end
