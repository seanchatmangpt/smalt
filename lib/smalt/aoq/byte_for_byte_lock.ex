defmodule Smalt.Aoq.ByteForByteLock do
  @moduledoc """
  Byte-for-byte lock verification using full 64-byte (128 lowercase hex) `sha512:` digests.

  Uses `:crypto.hash(:sha512, payload)` and constant-time `:crypto.hash_equals/2`.
  Rejects missing prefixes, truncated (e.g. 64-hex) digests, uppercase hex characters,
  and non-hex characters fail-closed with refusal code `0xE820`.
  """

  @refusal_code 0xE820
  @sha512_prefix "sha512:"
  @sha512_hex_len 128
  @sha512_byte_len 64

  @type refusal :: {:error, {0xE820, atom()}}

  @doc """
  Returns the refusal code used for digest lock rejections (`0xE820`).
  """
  @spec refusal_code() :: 0xE820
  def refusal_code, do: @refusal_code

  @doc """
  Computes a canonical lowercase 128-hex `sha512:` digest for `payload`.
  """
  @spec digest(iodata()) :: String.t()
  def digest(payload) do
    raw = :crypto.hash(:sha512, payload)
    IO.iodata_to_binary([@sha512_prefix, Base.encode16(raw, case: :lower)])
  end

  @doc """
  Parses and validates a `sha512:` digest string into its raw 64-byte binary.

  Rejects non-binary values, missing/invalid prefixes, truncated (64-hex) or
  wrong-length hex strings, uppercase hex digits, and non-hex bytes with
  `{:error, {0xE820, reason}}`.
  """
  @spec parse_digest(term()) :: {:ok, <<_::512>>} | refusal()
  def parse_digest(<<@sha512_prefix, hex::binary>>) do
    cond do
      byte_size(hex) == 64 ->
        {:error, {@refusal_code, :truncated_sha512_hex}}

      byte_size(hex) != @sha512_hex_len ->
        {:error, {@refusal_code, :invalid_sha512_length}}

      not lowercase_hex?(hex) ->
        {:error, {@refusal_code, :non_lowercase_or_invalid_hex}}

      true ->
        case Base.decode16(hex, case: :lower) do
          {:ok, <<raw::binary-size(@sha512_byte_len)>>} ->
            {:ok, raw}

          :error ->
            {:error, {@refusal_code, :invalid_hex}}
        end
    end
  end

  def parse_digest(other) when is_binary(other),
    do: {:error, {@refusal_code, :invalid_digest_prefix}}

  def parse_digest(_other),
    do: {:error, {@refusal_code, :invalid_digest_type}}

  @doc """
  Verifies that `payload` matches the expected lowercase 128-hex `sha512:` digest
  using constant-time `:crypto.hash_equals/2`.
  """
  @spec verify(iodata(), term()) :: :ok | refusal()
  def verify(payload, expected_digest) do
    with {:ok, expected_raw} <- parse_digest(expected_digest) do
      actual_raw = :crypto.hash(:sha512, payload)

      if :crypto.hash_equals(actual_raw, expected_raw) do
        :ok
      else
        {:error, {@refusal_code, :digest_mismatch}}
      end
    end
  end

  @doc """
  Verifies two lowercase 128-hex `sha512:` digest strings for equality using
  constant-time `:crypto.hash_equals/2`.
  """
  @spec verify_equal(term(), term()) :: :ok | refusal()
  def verify_equal(actual_digest, expected_digest) do
    with {:ok, actual_raw} <- parse_digest(actual_digest),
         {:ok, expected_raw} <- parse_digest(expected_digest) do
      if :crypto.hash_equals(actual_raw, expected_raw) do
        :ok
      else
        {:error, {@refusal_code, :digest_mismatch}}
      end
    end
  end

  defp lowercase_hex?(<<>>), do: true

  defp lowercase_hex?(<<byte, rest::binary>>)
       when (byte >= ?0 and byte <= ?9) or (byte >= ?a and byte <= ?f) do
    lowercase_hex?(rest)
  end

  defp lowercase_hex?(_), do: false
end
