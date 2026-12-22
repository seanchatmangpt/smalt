defmodule Smalt.Aoq.PccfV2EnvelopeTest do
  use ExUnit.Case, async: true

  import Bitwise

  alias Smalt.Aoq.PccfV2Envelope

  @envelope_bytes 768
  @body_bytes 704
  @digest_bytes 64
  @refusal_code 0xE607

  defp flip_bit(bin, byte_index, bit_mask \\ 0x01) do
    <<prefix::binary-size(byte_index), byte, suffix::binary>> = bin
    <<prefix::binary, bxor(byte, bit_mask), suffix::binary>>
  end

  describe "layout constants" do
    test "exposes 768-byte envelope with 704+64 split and 0xE607 refusal code" do
      assert PccfV2Envelope.envelope_bytes() == @envelope_bytes
      assert PccfV2Envelope.body_bytes() == @body_bytes
      assert PccfV2Envelope.digest_bytes() == @digest_bytes
      assert PccfV2Envelope.body_bytes() + PccfV2Envelope.digest_bytes() == @envelope_bytes
      assert PccfV2Envelope.refusal_code() == @refusal_code
    end
  end

  describe "seal/1 and verify/1 happy path" do
    test "seals a 704-byte body into a 768-byte envelope with trailing SHA-512 digest" do
      body = :binary.copy(<<0xA5>>, @body_bytes)
      expected_digest = :crypto.hash(:sha512, body)

      assert {:ok, envelope} = PccfV2Envelope.seal(body)
      assert byte_size(envelope) == @envelope_bytes

      <<sealed_body::binary-size(@body_bytes), sealed_digest::binary-size(@digest_bytes)>> =
        envelope

      assert sealed_body == body
      assert sealed_digest == expected_digest
      assert byte_size(sealed_digest) == @digest_bytes
      assert :crypto.hash_equals(sealed_digest, expected_digest)
    end

    test "verifies a valid sealed envelope and returns the exact 704-byte body" do
      body = for i <- 0..(@body_bytes - 1), into: <<>>, do: <<rem(i, 256)>>

      assert {:ok, envelope} = PccfV2Envelope.seal(body)
      assert {:ok, ^body} = PccfV2Envelope.verify(envelope)
    end
  end

  describe "seal/1 red witnesses" do
    test "rejects bodies not equal to 704 bytes with 0xE607 length mismatch" do
      for size <- [0, 672, 703, 705, 736, 768] do
        assert {:error, {:refusal, @refusal_code, :pccf_v2_length_mismatch}} =
                 PccfV2Envelope.seal(:binary.copy(<<0x00>>, size))
      end
    end
  end

  describe "verify/1 red witnesses" do
    test "rejects 736 B, 767 B, and 769 B envelopes with 0xE607 length mismatch" do
      for size <- [736, 767, 769] do
        assert {:error, {:refusal, @refusal_code, :pccf_v2_length_mismatch}} =
                 PccfV2Envelope.verify(:binary.copy(<<0x5A>>, size))
      end
    end

    test "rejects 1-bit tamper in body or digest with 0xE607 digest mismatch" do
      body = :binary.copy(<<0x3C>>, @body_bytes)
      assert {:ok, envelope} = PccfV2Envelope.seal(body)

      for {byte_index, mask} <- [{0, 0x01}, {703, 0x80}, {704, 0x01}, {767, 0x80}] do
        tampered = flip_bit(envelope, byte_index, mask)
        assert byte_size(tampered) == @envelope_bytes

        assert {:error, {:refusal, @refusal_code, :pccf_v2_digest_mismatch}} =
                 PccfV2Envelope.verify(tampered)
      end
    end
  end
end
