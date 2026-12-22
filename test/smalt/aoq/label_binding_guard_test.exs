defmodule Smalt.Aoq.LabelBindingGuardTest do
  use ExUnit.Case, async: true

  alias Smalt.Aoq.LabelBindingGuard

  @refusal {:error, {0xE605, :invalid_label_binding}}

  defp flip_bit(bin, byte_offset, bit_mask \\ 0x01) do
    <<prefix::binary-size(byte_offset), byte, suffix::binary>> = bin
    <<prefix::binary, Bitwise.bxor(byte, bit_mask), suffix::binary>>
  end

  defp assert_no_label_leak(error_tuple, secret_a, secret_b) do
    assert error_tuple == @refusal
    encoded = :erlang.term_to_binary(error_tuple)
    inspected = inspect(error_tuple)

    for secret <- [secret_a, secret_b], is_binary(secret) and byte_size(secret) >= 4 do
      for offset <- 0..(byte_size(secret) - 4) do
        slice = binary_part(secret, offset, 4)
        assert :binary.match(encoded, slice) == :nomatch
        refute String.contains?(inspected, slice)
      end
    end
  end

  test "accepts exact 32-byte label binding match with :ok" do
    assert LabelBindingGuard.label_bytes() == 32
    assert LabelBindingGuard.offset_range() == {0xA0, 0xC0}
    assert LabelBindingGuard.refusal_code() == 0xE605

    label = :binary.copy(<<0x55>>, 32)
    expected = :binary.copy(<<0x55>>, 32)

    assert :ok = LabelBindingGuard.validate(label, expected)
  end

  test "red witness: refuses 1-bit flip across any byte position with 0xE605 and leaks zero bytes" do
    expected = "CANARY-EXPECTED-LABEL-0123456789"
    assert byte_size(expected) == 32

    for offset <- [0, 15, 31], bit <- [0x01, 0x80] do
      flipped = flip_bit(expected, offset, bit)
      result = LabelBindingGuard.validate(flipped, expected)

      assert result == @refusal
      assert_no_label_leak(result, flipped, expected)
    end
  end

  test "red witness: refuses wrong-length labels and non-binaries with 0xE605 and leaks zero bytes" do
    expected = "CANARY-EXPECTED-LABEL-0123456789"
    short_label = binary_part(expected, 0, 31)
    long_label = expected <> <<0xAA>>
    empty_label = <<>>

    for candidate <- [short_label, long_label, empty_label, :not_a_binary, 123] do
      result = LabelBindingGuard.validate(candidate, expected)
      assert result == @refusal
      assert_no_label_leak(result, candidate, expected)

      reverse_result = LabelBindingGuard.validate(expected, candidate)
      assert reverse_result == @refusal
      assert_no_label_leak(reverse_result, expected, candidate)
    end
  end
end
