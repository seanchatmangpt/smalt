defmodule ExposureLens.CleanRoomLedger do
  @moduledoc """
  Public-spec provenance ledger and ToS/trademark restriction guard (`VW-02`, `VW-03`, `0xEA0B`).
  """

  alias ExposureLens.WireCodec

  @spec register_adapter(map()) :: {:ok, map()} | {:error, {non_neg_integer(), atom()}}
  def register_adapter(adapter) when is_map(adapter) do
    spec_digest = Map.get(adapter, :clean_room_spec_digest)
    benchmark_publish = Map.get(adapter, :publish_restricted_benchmark, false)
    trademark_clone = Map.get(adapter, :trademark_ui_clone, false)

    cond do
      WireCodec.validate_ni_sha512(spec_digest) != :ok ->
        {:error, {0xEA0B, :missing_clean_room_spec_digest}}

      benchmark_publish == true ->
        {:error, {0xEA0B, :restricted_benchmark_publication}}

      trademark_clone == true ->
        {:error, {0xEA0B, :trademark_ui_clone_forbidden}}

      true ->
        {:ok,
         %{
           adapter_id: Map.fetch!(adapter, :adapter_id),
           clean_room_spec_digest: spec_digest,
           public_spec_url: Map.get(adapter, :public_spec_url),
           status: :CLEAN_ROOM_VERIFIED
         }}
    end
  end

  def register_adapter(_), do: {:error, {0xEA0B, :invalid_adapter_record}}
end
