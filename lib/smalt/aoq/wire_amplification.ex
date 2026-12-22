defmodule Smalt.Aoq.WireAmplification do
  @moduledoc """
  Pure wire-amplification calculations for AoQ frames (`192 B` header prefix
  followed by `64 B`-padded payload morsels).
  """

  @prefix_bytes 192
  @morsel_bytes 64
  @table_payload_bytes [256, 1350, 4080, 16_384, 65_536]

  @type metrics :: %{
          payload_bytes: pos_integer(),
          pad_bytes: non_neg_integer(),
          morsels: pos_integer(),
          total_bytes: pos_integer(),
          amplification: float()
        }

  @doc """
  Returns the AoQ wire header prefix size in bytes (`192`).
  """
  @spec prefix_bytes() :: pos_integer()
  def prefix_bytes, do: @prefix_bytes

  @doc """
  Returns the AoQ payload morsel alignment unit in bytes (`64`).
  """
  @spec morsel_bytes() :: pos_integer()
  def morsel_bytes, do: @morsel_bytes

  @doc """
  Computes wire-framing metrics for a positive `payload_bytes` size.

  The payload is padded up to an exact multiple of `64 B` morsels, prefixed by
  the `192 B` AoQ wire header:

    * `morsels = div(payload_bytes + 63, 64)`
    * `pad_bytes = morsels * 64 - payload_bytes`
    * `total_bytes = 192 + payload_bytes + pad_bytes`
    * `amplification = total_bytes / payload_bytes`
  """
  @spec metrics(pos_integer()) :: metrics()
  def metrics(payload_bytes) when is_integer(payload_bytes) and payload_bytes > 0 do
    morsels = div(payload_bytes + @morsel_bytes - 1, @morsel_bytes)
    pad_bytes = morsels * @morsel_bytes - payload_bytes
    total_bytes = @prefix_bytes + payload_bytes + pad_bytes

    %{
      payload_bytes: payload_bytes,
      pad_bytes: pad_bytes,
      morsels: morsels,
      total_bytes: total_bytes,
      amplification: total_bytes / payload_bytes
    }
  end

  @doc """
  Returns `metrics/1` for the reference payload sizes `[256, 1350, 4080, 16384, 65536]`.
  """
  @spec table() :: [metrics()]
  def table do
    Enum.map(@table_payload_bytes, &metrics/1)
  end
end
