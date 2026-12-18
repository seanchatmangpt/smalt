defmodule ExposureLens.DisclosureSealer do
  @moduledoc """
  Cross-channel `source_graph_sha512` lock (`0xEA07`) and `G_VAULT` secret redaction (`0xE549`).
  """

  alias ExposureLens.WireCodec

  @vault_keys [:raw_private_key, :api_secret, :hsm_pin, :session_token, :vault_secret]

  @doc "Ensure board, earnings, and filing outputs share one canonical `source_graph_sha512`."
  @spec verify_cross_channel_lock([map()]) ::
          {:ok, String.t()} | {:error, {non_neg_integer(), atom()}}
  def verify_cross_channel_lock([]), do: {:error, {0xEA07, :empty_channel_list}}

  def verify_cross_channel_lock(channels) when is_list(channels) do
    digests = Enum.map(channels, &Map.get(&1, :source_graph_sha512))

    cond do
      Enum.any?(digests, &(WireCodec.validate_ni_sha512(&1) != :ok)) ->
        {:error, {0xE882, :invalid_channel_digest}}

      length(Enum.uniq(digests)) != 1 ->
        {:error, {0xEA07, :cross_channel_digest_mismatch}}

      true ->
        {:ok, hd(digests)}
    end
  end

  @doc "Refuse payloads leaking `G_VAULT` secret keys (`0xE549`)."
  @spec verify_no_vault_leak(map()) :: :ok | {:error, {non_neg_integer(), atom()}}
  def verify_no_vault_leak(payload) when is_map(payload) do
    leaked =
      payload
      |> Map.keys()
      |> Enum.find(fn k -> k in @vault_keys end)

    if leaked do
      {:error, {0xE549, :g_vault_leak_detected}}
    else
      :ok
    end
  end
end
