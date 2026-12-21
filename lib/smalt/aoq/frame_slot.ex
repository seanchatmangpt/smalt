defmodule Smalt.Aoq.FrameSlot do
  @moduledoc """
  Pure 256-byte cacheline-padded slot wrapper for AoQ wire headers.

  Layout:
    * Bytes `0..191` (`192 B`): AoQ frame header prefix
    * Bytes `192..255` (`64 B`): strictly zero-filled padding

  Each slot is `256 B`, which is an exact multiple of the `128 B` M3 Max
  cacheline (`256 mod 128 == 0`), eliminating false sharing between adjacent
  slots in ring buffers and contiguous slot arrays.
  """

  @prefix_bytes 192
  @pad_bytes 64
  @slot_bytes @prefix_bytes + @pad_bytes
  @cacheline_bytes 128
  @zero_pad <<0::size(@pad_bytes * 8)>>

  @spec prefix_bytes() :: pos_integer()
  def prefix_bytes, do: @prefix_bytes

  @spec pad_bytes() :: pos_integer()
  def pad_bytes, do: @pad_bytes

  @spec slot_bytes() :: pos_integer()
  def slot_bytes, do: @slot_bytes

  @spec cacheline_bytes() :: pos_integer()
  def cacheline_bytes, do: @cacheline_bytes

  @spec zero_pad() :: binary()
  def zero_pad, do: @zero_pad

  @doc """
  Wraps a 192-byte prefix into a 256-byte zero-padded cacheline-aligned slot.
  """
  @spec pack(binary()) :: {:ok, binary()} | {:error, :invalid_prefix_length}
  def pack(prefix) when is_binary(prefix) and byte_size(prefix) == @prefix_bytes do
    {:ok, <<prefix::binary-size(@prefix_bytes), @zero_pad::binary-size(@pad_bytes)>>}
  end

  def pack(prefix) when is_binary(prefix) do
    {:error, :invalid_prefix_length}
  end

  @doc """
  Like `pack/1`, but raises `ArgumentError` if the prefix is not exactly 192 bytes.
  """
  @spec pack!(binary()) :: binary()
  def pack!(prefix) do
    case pack(prefix) do
      {:ok, slot} ->
        slot

      {:error, :invalid_prefix_length} ->
        raise ArgumentError,
              "expected #{@prefix_bytes}-byte AoQ prefix, got #{byte_size(prefix)} bytes"
    end
  end

  @doc """
  Extracts the 192-byte prefix from a 256-byte slot, failing closed if the
  slot length is wrong or any byte in the 64-byte padding tail is non-zero.
  """
  @spec unpack(binary()) ::
          {:ok, binary()} | {:error, :invalid_slot_length | :nonzero_padding}
  def unpack(<<prefix::binary-size(@prefix_bytes), @zero_pad::binary-size(@pad_bytes)>>) do
    {:ok, prefix}
  end

  def unpack(slot) when is_binary(slot) and byte_size(slot) == @slot_bytes do
    {:error, :nonzero_padding}
  end

  def unpack(slot) when is_binary(slot) do
    {:error, :invalid_slot_length}
  end

  @doc """
  Like `unpack/1`, but raises `ArgumentError` on invalid length or non-zero padding.
  """
  @spec unpack!(binary()) :: binary()
  def unpack!(slot) do
    case unpack(slot) do
      {:ok, prefix} ->
        prefix

      {:error, :invalid_slot_length} ->
        raise ArgumentError,
              "expected #{@slot_bytes}-byte AoQ slot, got #{byte_size(slot)} bytes"

      {:error, :nonzero_padding} ->
        raise ArgumentError, "AoQ slot #{@pad_bytes}-byte padding tail must be strictly zero"
    end
  end

  @doc """
  Returns `true` if `slot` is a valid 256-byte slot with an all-zero 64-byte pad.
  """
  @spec valid?(binary()) :: boolean()
  def valid?(slot) when is_binary(slot) do
    match?({:ok, _}, unpack(slot))
  end

  @doc """
  Returns `true` if the byte size is aligned to the 128-byte cacheline boundary.
  """
  @spec aligned?(binary() | non_neg_integer()) :: boolean()
  def aligned?(slot) when is_binary(slot) do
    rem(byte_size(slot), @cacheline_bytes) == 0
  end

  def aligned?(byte_len) when is_integer(byte_len) and byte_len >= 0 do
    rem(byte_len, @cacheline_bytes) == 0
  end

  @doc """
  Returns the byte offset for slot `index` in a contiguous slot array.
  Guaranteed to be a multiple of 128 bytes.
  """
  @spec slot_offset(non_neg_integer()) :: non_neg_integer()
  def slot_offset(index) when is_integer(index) and index >= 0 do
    index * @slot_bytes
  end
end
