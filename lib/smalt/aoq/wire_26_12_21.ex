defmodule Smalt.Aoq.Wire261221 do
  @moduledoc """
  Pure Elixir byte-for-byte decoder/encoder for the 192-byte (384 hex char)
  AoQ 26.12.21 wire header (`test/data/aoq_26_12_21_golden.hex`).

  Also emits the canonical `0xE607` refusal tuple for `PccfV2` 768 B size
  mismatches (leaving `0xE501` untouched).

  ## Canonical `aoq_wire::AoqPrefix` Field Mapping (`0x08..0xC0`)

  | Offset       | Elixir Field  | `aoq_wire::AoqPrefix` |
  | ------------ | ------------- | --------------------- |
  | `0x08..0x10` | `sequence`    | `lease_epoch`         |
  | `0x10..0x18` | `timestamp`   | `frame_seq`           |
  | `0x18..0x1A` | `flags`       | `profile_id`          |
  | `0x1A..0x1C` | `kind`        | `flags`               |
  | `0x1C..0x20` | `payload_len` | `payload_len`         |
  | `0x20..0x24` | `tag`         | `gleif_elf`           |
  | `0x24..0x30` | `nonce`       | `aead_iv`             |
  | `0x30..0x40` | `session_id`  | `prefix_tag`          |
  | `0x40..0x80` | `sig_block`   | `slab_sha512`         |
  | `0x80..0xA0` | `digest_a`    | `lease_nonce`         |
  | `0xA0..0xC0` | `digest_b`    | `label_binding`       |
  """

  @magic <<0x41, 0x4F, 0x51, 0x00>>
  @version <<0x26, 0x12, 0x21, 0x00>>
  @header_bytes 192
  @slot256_bytes 256
  @max_payload 65_536
  @profile_cnsa2_nss 0x0014
  @profile_eu_nato_hybrid 0x0015
  @flag_known_mask 0x000F
  @pccf_v2_bytes 768
  @refusal_pccf_v2_mismatch 0xE607

  @type t :: %__MODULE__{
          magic: binary(),
          version: binary(),
          sequence: non_neg_integer(),
          timestamp: non_neg_integer(),
          flags: non_neg_integer(),
          kind: non_neg_integer(),
          payload_len: non_neg_integer(),
          tag: binary(),
          nonce: binary(),
          session_id: binary(),
          sig_block: binary(),
          digest_a: binary(),
          digest_b: binary()
        }

  defstruct [
    :magic,
    :version,
    :sequence,
    :timestamp,
    :flags,
    :kind,
    :payload_len,
    :tag,
    :nonce,
    :session_id,
    :sig_block,
    :digest_a,
    :digest_b
  ]

  @spec magic() :: binary()
  def magic, do: @magic

  @spec version() :: binary()
  def version, do: @version

  @spec header_bytes() :: pos_integer()
  def header_bytes, do: @header_bytes

  @doc """
  Return the `256`-byte slot size (`2 x 128 B` ARM64 cacheline-aligned slot).
  """
  @spec slot256_bytes() :: pos_integer()
  def slot256_bytes, do: @slot256_bytes

  @spec pccf_v2_bytes() :: pos_integer()
  def pccf_v2_bytes, do: @pccf_v2_bytes

  @spec refusal_code_pccf_v2_mismatch() :: non_neg_integer()
  def refusal_code_pccf_v2_mismatch, do: @refusal_pccf_v2_mismatch

  @spec decode_hex(String.t()) :: {:ok, t()} | {:error, atom()}
  def decode_hex(hex) when is_binary(hex) do
    trimmed = String.trim(hex)

    case Base.decode16(trimmed, case: :mixed) do
      {:ok, bin} -> decode(bin)
      :error -> {:error, :invalid_hex}
    end
  end

  @spec decode(binary()) :: {:ok, t()} | {:error, atom()}
  def decode(bin) when is_binary(bin) and byte_size(bin) != @header_bytes do
    {:error, :invalid_length}
  end

  def decode(<<
        magic::binary-size(4),
        version::binary-size(4),
        sequence::big-unsigned-integer-size(64),
        timestamp::big-unsigned-integer-size(64),
        flags::big-unsigned-integer-size(16),
        kind::big-unsigned-integer-size(16),
        payload_len::big-unsigned-integer-size(32),
        tag::binary-size(4),
        nonce::binary-size(12),
        session_id::binary-size(16),
        sig_block::binary-size(64),
        digest_a::binary-size(32),
        digest_b::binary-size(32)
      >>) do
    cond do
      magic != @magic ->
        {:error, :invalid_magic}

      version != @version ->
        {:error, :invalid_version}

      flags != @profile_cnsa2_nss and flags != @profile_eu_nato_hybrid ->
        {:error, :bad_profile}

      Bitwise.band(kind, Bitwise.bnot(@flag_known_mask)) != 0 ->
        {:error, :unknown_flags}

      payload_len > @max_payload ->
        {:error, :payload_too_large}

      not valid_gleif_elf?(tag) ->
        {:error, :bad_gleif_elf}

      true ->
        {:ok,
         %__MODULE__{
           magic: magic,
           version: version,
           sequence: sequence,
           timestamp: timestamp,
           flags: flags,
           kind: kind,
           payload_len: payload_len,
           tag: tag,
           nonce: nonce,
           session_id: session_id,
           sig_block: sig_block,
           digest_a: digest_a,
           digest_b: digest_b
         }}
    end
  end

  defp valid_gleif_elf?(<<a, b, c, d>>) do
    gleif_char?(a) and gleif_char?(b) and gleif_char?(c) and gleif_char?(d)
  end

  defp gleif_char?(b), do: b in ?A..?Z or b in ?0..?9

  @spec encode(t()) :: {:ok, binary()} | {:error, atom()}
  def encode(%__MODULE__{} = h) do
    cond do
      h.magic != @magic ->
        {:error, :invalid_magic}

      h.version != @version ->
        {:error, :invalid_version}

      h.flags != @profile_cnsa2_nss and h.flags != @profile_eu_nato_hybrid ->
        {:error, :bad_profile}

      Bitwise.band(h.kind, Bitwise.bnot(@flag_known_mask)) != 0 ->
        {:error, :unknown_flags}

      h.payload_len > @max_payload ->
        {:error, :payload_too_large}

      not valid_gleif_elf?(h.tag) ->
        {:error, :bad_gleif_elf}

      true ->
        {:ok,
         <<
           h.magic::binary-size(4),
           h.version::binary-size(4),
           h.sequence::big-unsigned-integer-size(64),
           h.timestamp::big-unsigned-integer-size(64),
           h.flags::big-unsigned-integer-size(16),
           h.kind::big-unsigned-integer-size(16),
           h.payload_len::big-unsigned-integer-size(32),
           h.tag::binary-size(4),
           h.nonce::binary-size(12),
           h.session_id::binary-size(16),
           h.sig_block::binary-size(64),
           h.digest_a::binary-size(32),
           h.digest_b::binary-size(32)
         >>}
    end
  end

  @doc """
  Check `payload_len + pad_len == morsel_count * 64` (parity with
  `aoq_wire::AoqPrefix::check_alignment`).
  """
  @spec check_alignment(non_neg_integer(), non_neg_integer()) :: :ok | {:error, :bad_alignment}
  def check_alignment(payload_len, pad_len)
      when is_integer(payload_len) and payload_len >= 0 and
             is_integer(pad_len) and pad_len >= 0 do
    total = payload_len + pad_len

    if rem(total, 64) == 0 and payload_len <= @max_payload do
      :ok
    else
      {:error, :bad_alignment}
    end
  end

  @doc """
  Validate a `PccfV2` payload length, returning `{:error, {:refusal, 0xE607, :pccf_v2_length_mismatch}}`
  when `byte_size(bin) != 768`.
  """
  @spec check_pccf_v2(binary()) :: :ok | {:error, {:refusal, non_neg_integer(), atom()}}
  def check_pccf_v2(bin) when is_binary(bin) do
    if byte_size(bin) == @pccf_v2_bytes do
      :ok
    else
      {:error, {:refusal, @refusal_pccf_v2_mismatch, :pccf_v2_length_mismatch}}
    end
  end
end
