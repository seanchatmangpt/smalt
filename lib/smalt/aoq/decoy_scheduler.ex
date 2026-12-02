defmodule Smalt.Aoq.DecoyScheduler do
  @moduledoc """
  Decoy generation and silent receive-side shunting for the constant-rate AoQ1 pacer.

  Wire format authority is fmam `bank_06_transport.rs` (`CONST1350` / `DECOY1350`, 1350 B
  frames: 64 B AoQ1 header, 40 B `AQ13` sub-header with kind/version/payload_len/32 B MAC,
  payload <= 1246 B, deterministic pad). This module does NOT implement that codec or its
  BLAKE3 MAC: encoding and decoding are delegated to a `Smalt.Aoq.DecoyScheduler.Codec`
  implementation (production: the fmam wafer `0x0601 TransportAoqFrame`; `Smalt.Cgap.Bridge`
  currently exposes no CONST1350/DECOY1350 entry point).
  """

  @mtu 1350
  @max_payload 1246

  defmodule Codec do
    @moduledoc "Encoder/decoder contract for 1350 B constant-rate frames."
    @type kind :: :real | :decoy
    @type header :: %{
            epoch: non_neg_integer(),
            key_id: non_neg_integer(),
            frame_ordinal: non_neg_integer(),
            seq: non_neg_integer()
          }
    @callback encode(kind(), header(), binary()) :: {:ok, binary()} | {:error, term()}
    @callback decode(binary()) ::
                {:ok, %{kind: kind(), payload: binary(), header: map()}} | {:error, term()}
  end

  @spec mtu() :: 1350
  def mtu, do: @mtu

  @spec max_payload() :: 1246
  def max_payload, do: @max_payload

  @doc "Builds one decoy frame (empty payload; frame is exactly 1350 B or a typed error)."
  @spec decoy_frame(module(), Codec.header()) :: {:ok, binary()} | {:error, term()}
  def decoy_frame(codec, header) do
    with {:ok, frame} <- codec.encode(:decoy, header, <<>>) do
      check_length(frame)
    end
  end

  @doc "Builds one real frame; payloads over 1246 B are refused."
  @spec real_frame(module(), Codec.header(), binary()) :: {:ok, binary()} | {:error, term()}
  def real_frame(_codec, _header, payload) when byte_size(payload) > @max_payload do
    {:error, {:payload_too_large, byte_size(payload), @max_payload}}
  end

  def real_frame(codec, header, payload) when is_binary(payload) do
    with {:ok, frame} <- codec.encode(:real, header, payload) do
      check_length(frame)
    end
  end

  @doc """
  Receive-side filter: decoys are silently shunted (`:shunted`, nothing delivered),
  real frames yield `{:deliver, payload}`, malformed frames fail closed.
  """
  @spec receive_frame(module(), binary()) :: :shunted | {:deliver, binary()} | {:error, term()}
  def receive_frame(codec, frame) when is_binary(frame) do
    with {:ok, _} <- check_length(frame),
         {:ok, decoded} <- codec.decode(frame) do
      case decoded.kind do
        :decoy -> :shunted
        :real -> {:deliver, decoded.payload}
      end
    end
  end

  defp check_length(frame) when byte_size(frame) == @mtu, do: {:ok, frame}
  defp check_length(frame), do: {:error, {:bad_frame_length, byte_size(frame), @mtu}}
end
