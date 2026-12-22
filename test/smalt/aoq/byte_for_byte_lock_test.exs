defmodule Smalt.Aoq.ByteForByteLockTest do
  use ExUnit.Case, async: true

  alias Smalt.Aoq.ByteForByteLock

  @golden_path Path.expand("../../data/aoq_26_12_21_golden.hex", __DIR__)
  @refusal_code 0xE820

  defp golden_raw do
    @golden_path |> File.read!() |> String.trim() |> Base.decode16!(case: :mixed)
  end

  defp flip_byte(bin, offset) do
    <<prefix::binary-size(offset), byte, suffix::binary>> = bin
    <<prefix::binary, Bitwise.bxor(byte, 0x01), suffix::binary>>
  end

  test "positive roundtrip on aoq_26_12_21_golden.hex" do
    raw = golden_raw()
    expected_raw = :crypto.hash(:sha512, raw)
    expected_digest = "sha512:" <> Base.encode16(expected_raw, case: :lower)

    assert ByteForByteLock.refusal_code() == @refusal_code

    digest = ByteForByteLock.digest(raw)
    assert digest == expected_digest
    assert String.starts_with?(digest, "sha512:")
    assert byte_size(digest) == 7 + 128

    assert {:ok, ^expected_raw} = ByteForByteLock.parse_digest(digest)
    assert :ok = ByteForByteLock.verify(raw, digest)
    assert :ok = ByteForByteLock.verify_equal(digest, expected_digest)
  end

  test "red witness: rejects 64-hex truncated digest with 0xE820" do
    raw = golden_raw()
    <<"sha512:", hex::binary-size(128)>> = ByteForByteLock.digest(raw)
    truncated = "sha512:" <> binary_part(hex, 0, 64)

    assert {:error, {@refusal_code, :truncated_sha512_hex}} =
             ByteForByteLock.parse_digest(truncated)

    assert {:error, {@refusal_code, :truncated_sha512_hex}} =
             ByteForByteLock.verify(raw, truncated)

    assert {:error, {@refusal_code, :truncated_sha512_hex}} =
             ByteForByteLock.verify_equal(truncated, ByteForByteLock.digest(raw))
  end

  test "red witness: rejects uppercase hex digest with 0xE820" do
    raw = golden_raw()
    <<"sha512:", hex::binary-size(128)>> = ByteForByteLock.digest(raw)
    uppercase = "sha512:" <> String.upcase(hex)

    assert {:error, {@refusal_code, :non_lowercase_or_invalid_hex}} =
             ByteForByteLock.parse_digest(uppercase)

    assert {:error, {@refusal_code, :non_lowercase_or_invalid_hex}} =
             ByteForByteLock.verify(raw, uppercase)

    assert {:error, {@refusal_code, :non_lowercase_or_invalid_hex}} =
             ByteForByteLock.verify_equal(uppercase, ByteForByteLock.digest(raw))
  end

  test "red witness: rejects 1-byte flip in golden payload with 0xE820" do
    raw = golden_raw()
    digest = ByteForByteLock.digest(raw)
    flipped = flip_byte(raw, 0)
    flipped_digest = ByteForByteLock.digest(flipped)

    refute flipped == raw
    refute flipped_digest == digest

    assert {:error, {@refusal_code, :digest_mismatch}} =
             ByteForByteLock.verify(flipped, digest)

    assert {:error, {@refusal_code, :digest_mismatch}} =
             ByteForByteLock.verify_equal(flipped_digest, digest)
  end
end
