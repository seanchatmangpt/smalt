defmodule ExposureLens.CleanRoomLedger do
  @moduledoc """
  Public-spec provenance ledger and ToS/trademark restriction guard (`VW-02`, `VW-03`, `0xEA0B`).
  """

  alias ExposureLens.WireCodec

  @spec valid_spec_digest?(term()) :: boolean()
  def valid_spec_digest?(<<"ni:///sha-512;", _::binary>> = digest)
      when byte_size(digest) == 100 do
    WireCodec.validate_ni_sha512(digest) == :ok
  end

  def valid_spec_digest?(_), do: false

  @spec register_adapter(map()) :: {:ok, map()} | {:error, {non_neg_integer(), atom()}}
  def register_adapter(adapter) when is_map(adapter) do
    spec_digest = Map.get(adapter, :clean_room_spec_digest)
    benchmark_publish = Map.get(adapter, :publish_restricted_benchmark, false)
    trademark_clone = Map.get(adapter, :trademark_ui_clone, false)
    adapter_id = Map.get(adapter, :adapter_id)

    cond do
      not valid_spec_digest?(spec_digest) ->
        {:error, {0xEA0B, :missing_clean_room_spec_digest}}

      benchmark_publish == true ->
        {:error, {0xEA0B, :restricted_benchmark_publication}}

      trademark_clone == true ->
        {:error, {0xEA0B, :trademark_ui_clone_forbidden}}

      not is_binary(adapter_id) or String.trim(adapter_id) == "" ->
        {:error, {0xEA0B, :missing_adapter_id}}

      true ->
        {:ok,
         %{
           adapter_id: adapter_id,
           clean_room_spec_digest: spec_digest,
           public_spec_url: Map.get(adapter, :public_spec_url),
           status: :CLEAN_ROOM_VERIFIED
         }}
    end
  end

  def register_adapter(_), do: {:error, {0xEA0B, :invalid_adapter_record}}
end
