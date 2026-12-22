defmodule Smalt.Aoq.FrameSlotTest do
  use ExUnit.Case, async: true

  alias Smalt.Aoq.FrameSlot

  @golden_path Path.expand("../../data/aoq_26_12_21_golden.hex", __DIR__)

  defp golden_header do
    {:ok, raw} = @golden_path |> File.read!() |> String.trim() |> Base.decode16(case: :mixed)
    raw
  end

  test "slot size is 256 bytes and 128-byte aligned" do
    raw = golden_header()
    assert byte_size(raw) == 192

    assert {:ok, slot} = FrameSlot.pack(raw)
    assert byte_size(slot) == 256
    assert rem(byte_size(slot), 128) == 0
    assert binary_part(slot, 192, 64) == :binary.copy(<<0>>, 64)
  end

  test "roundtrips a 192-byte AoQ 26.12.21 header through 256-byte slot" do
    raw = golden_header()

    assert {:ok, slot} = FrameSlot.pack(raw)
    assert {:ok, ^raw} = FrameSlot.unpack(slot)
  end

  test "red witness: rejects non-192-byte prefix on pack" do
    raw = golden_header()

    assert {:error, :invalid_prefix_length} = FrameSlot.pack(binary_part(raw, 0, 191))
    assert {:error, :invalid_prefix_length} = FrameSlot.pack(<<raw::binary, 0>>)
    assert {:error, :invalid_prefix_length} = FrameSlot.pack(<<>>)
  end

  test "red witness: rejects non-zero pad byte and wrong slot length on unpack" do
    raw = golden_header()
    {:ok, slot} = FrameSlot.pack(raw)

    dirty_first = <<binary_part(slot, 0, 192)::binary, 1, binary_part(slot, 193, 63)::binary>>
    dirty_last = <<binary_part(slot, 0, 255)::binary, 0xFF>>

    assert {:error, :nonzero_padding} = FrameSlot.unpack(dirty_first)
    assert {:error, :nonzero_padding} = FrameSlot.unpack(dirty_last)
    assert {:error, :invalid_slot_length} = FrameSlot.unpack(binary_part(slot, 0, 255))
    assert {:error, :invalid_slot_length} = FrameSlot.unpack(<<slot::binary, 0>>)
  end
end
