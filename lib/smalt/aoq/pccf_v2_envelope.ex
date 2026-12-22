defmodule Smalt.Aoq.PccfV2Envelope do
  @moduledoc """
  Pure 768-byte PCCF v2 envelope framing for AoQ.

  Layout:
    * Bytes `0..703` (`704` bytes): opaque envelope body
    * Bytes `704..767` (`64` bytes): `:crypto.hash(:sha512, body)`

  Cacheline alignment: `768 B = 12 x 64 B x86 = 6 x 128 B ARM64`.
  """

  @envelope_bytes 768
  @body_bytes 704
  @digest_bytes 64
  @refusal_code 0xE607

  @type refusal :: {:refusal, 0xE607, :pccf_v2_length_mismatch | :pccf_v2_digest_mismatch}

  @spec envelope_bytes() :: 768
  def envelope_bytes, do: @envelope_bytes

  @spec body_bytes() :: 704
  def body_bytes, do: @body_bytes

  @spec digest_bytes() :: 64
  def digest_bytes, do: @digest_bytes

  @spec refusal_code() :: 0xE607
  def refusal_code, do: @refusal_code

  @doc """
  Seals a 704-byte body into a 768-byte PCCF v2 envelope by appending its
  64-byte SHA-512 digest.
  """
  @spec seal(binary()) :: {:ok, <<_::6144>>} | {:error, refusal()}
  def seal(body) when is_binary(body) and byte_size(body) == @body_bytes do
    digest = :crypto.hash(:sha512, body)
    {:ok, <<body::binary-size(@body_bytes), digest::binary-size(@digest_bytes)>>}
  end

  def seal(_invalid) do
    {:error, {:refusal, @refusal_code, :pccf_v2_length_mismatch}}
  end

  @doc """
  Verifies a 768-byte PCCF v2 envelope and returns its 704-byte body on success.
  """
  @spec verify(binary()) :: {:ok, <<_::5632>>} | {:error, refusal()}
  def verify(<<body::binary-size(@body_bytes), digest::binary-size(@digest_bytes)>>) do
    expected = :crypto.hash(:sha512, body)

    if :crypto.hash_equals(expected, digest) do
      {:ok, body}
    else
      {:error, {:refusal, @refusal_code, :pccf_v2_digest_mismatch}}
    end
  end

  def verify(_invalid) do
    {:error, {:refusal, @refusal_code, :pccf_v2_length_mismatch}}
  end
end
