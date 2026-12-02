defmodule Smalt.Cgap.Bridge do
  @moduledoc """
  Smalt integration bridge for `~/cgap` contracts:

    * `cgap-beam` (`aq_quic` 1350B QUIC framing, ALPN `aoq/1`, BEAM NIF ABI 2.17)
    * `cgap-aoq` (AOQ1 64B header codec, FNV-1a32 digest, window/scatter framing)
    * `wire-shm` (`WIR0` 16B big-endian frame codec, 4096B bookkeeping/slot layout, IEEE CRC-32)
  """

  import Bitwise

  # ---------------------------------------------------------------------------
  # cgap-beam / aq_quic constants
  # ---------------------------------------------------------------------------
  @quic_mtu 1350
  @aq_alpn "aoq/1"
  @dirty_io_bound_default 64
  @dirty_io_refusal :dirty_io_bound_refused

  @nif_abi %{
    module: :cgap_beam,
    major: 2,
    minor: 17,
    min_erts: "erts-14.0",
    vm_variant: "beam.vanilla",
    nif_count: 38
  }

  @aq_quic_nif_exports [
    {:aq_quic_open, 2},
    {:aq_quic_connect, 3},
    {:aq_quic_send, 2},
    {:aq_quic_recv, 2},
    {:aq_quic_serve, 4},
    {:aq_quic_accept, 2},
    {:aq_quic_accept_bi, 2},
    {:aq_quic_stream_open, 1},
    {:aq_quic_stream_send, 2},
    {:aq_quic_stream_recv, 2},
    {:aq_quic_stream_close, 1}
  ]

  # ---------------------------------------------------------------------------
  # cgap-aoq constants
  # ---------------------------------------------------------------------------
  @aoq1_magic 0x414F_5131
  @aoq1_version 3
  @aoq1_size_bytes 64
  @aoq_continuation 0xFFFF_FFFF
  @aoq_eos 0x0000_0000
  @aoq_meta_span_w64 120
  @aoq_meta_span_w8 64
  @aoq_tag_bytes 16
  @aoq_pad_bytes 56
  @aoq_eos_bytes 8
  @aoq_scratch_bytes 136

  @aoq_epochs %{
    genesis: 0,
    rotated1: 1,
    rotated2: 2,
    retired: 65_535
  }
  @aoq_epoch_by_code Map.new(@aoq_epochs, fn {k, v} -> {v, k} end)

  @fnv1a32_offset_basis 0x811C_9DC5
  @fnv1a32_prime 0x0100_0193

  # ---------------------------------------------------------------------------
  # wire-shm constants
  # ---------------------------------------------------------------------------
  @wire_shm_magic 0x5749_5230
  @wire_shm_header_len 16
  @wire_shm_book_len 4096
  @wire_shm_slot_len 4096
  @wire_shm_max_payload 4080
  @wire_shm_max_leased_slots 64

  # ---------------------------------------------------------------------------
  # cgap-beam / aq_quic API
  # ---------------------------------------------------------------------------

  @doc "Pinned 1350-byte QUIC UDP datagram MTU for `aq_quic` framing."
  @spec quic_mtu() :: pos_integer()
  def quic_mtu, do: @quic_mtu

  @doc "Required ALPN protocol token (`aoq/1`)."
  @spec aq_alpn() :: binary()
  def aq_alpn, do: @aq_alpn

  @doc "Default DirtyIo concurrent caller bound (64)."
  @spec dirty_io_bound_default() :: pos_integer()
  def dirty_io_bound_default, do: @dirty_io_bound_default

  @doc "Typed refusal atom returned when the DirtyIo caller bound is reached."
  @spec dirty_io_refusal() :: atom()
  def dirty_io_refusal, do: @dirty_io_refusal

  @doc "BEAM NIF ABI descriptor for `cgap_beam`."
  @spec nif_abi() :: map()
  def nif_abi, do: @nif_abi

  @doc "List of `aq_quic_*` NIF exports (`{name, arity}`)."
  @spec aq_quic_nif_exports() :: [{atom(), non_neg_integer()}]
  def aq_quic_nif_exports, do: @aq_quic_nif_exports

  @doc "Validates that a payload fits within a single 1350-byte QUIC frame."
  @spec frame_quic_datagram(binary()) ::
          {:ok, binary()} | {:error, {:quic_frame_too_large, non_neg_integer(), pos_integer()}}
  def frame_quic_datagram(payload) when is_binary(payload) do
    size = byte_size(payload)

    if size <= @quic_mtu do
      {:ok, payload}
    else
      {:error, {:quic_frame_too_large, size, @quic_mtu}}
    end
  end

  @doc "Splits a binary into `<= 1350`-byte QUIC frames."
  @spec chunk_quic_frames(binary()) :: [binary()]
  def chunk_quic_frames(<<>>), do: []

  def chunk_quic_frames(payload) when is_binary(payload) do
    do_chunk_quic(payload, [])
  end

  defp do_chunk_quic(<<>>, acc), do: Enum.reverse(acc)

  defp do_chunk_quic(bin, acc) when byte_size(bin) <= @quic_mtu do
    Enum.reverse([bin | acc])
  end

  defp do_chunk_quic(<<chunk::binary-size(@quic_mtu), rest::binary>>, acc) do
    do_chunk_quic(rest, [chunk | acc])
  end

  @doc "Validates the ALPN protocol token against `aoq/1`."
  @spec validate_alpn(binary()) :: :ok | {:error, {:unsupported_alpn, binary()}}
  def validate_alpn(@aq_alpn), do: :ok
  def validate_alpn(other) when is_binary(other), do: {:error, {:unsupported_alpn, other}}

  # ---------------------------------------------------------------------------
  # cgap-aoq API
  # ---------------------------------------------------------------------------

  @spec aoq1_magic() :: non_neg_integer()
  def aoq1_magic, do: @aoq1_magic

  @spec aoq1_version() :: pos_integer()
  def aoq1_version, do: @aoq1_version

  @spec aoq1_size_bytes() :: pos_integer()
  def aoq1_size_bytes, do: @aoq1_size_bytes

  @spec aoq_framing_constants() :: map()
  def aoq_framing_constants do
    %{
      continuation: @aoq_continuation,
      eos: @aoq_eos,
      meta_span_w64: @aoq_meta_span_w64,
      meta_span_w8: @aoq_meta_span_w8,
      tag_bytes: @aoq_tag_bytes,
      pad_bytes: @aoq_pad_bytes,
      eos_bytes: @aoq_eos_bytes,
      scratch_bytes: @aoq_scratch_bytes
    }
  end

  @spec aoq_epochs() :: map()
  def aoq_epochs, do: @aoq_epochs

  @doc "Computes FNV-1a 32-bit digest matching `cgap_aoq::codec::fnv1a32`."
  @spec fnv1a32(binary()) :: non_neg_integer()
  def fnv1a32(data) when is_binary(data) do
    do_fnv1a32(data, @fnv1a32_offset_basis)
  end

  defp do_fnv1a32(<<>>, hash), do: hash

  defp do_fnv1a32(<<byte, rest::binary>>, hash) do
    next = bxor(hash, byte) * @fnv1a32_prime &&& 0xFFFF_FFFF
    do_fnv1a32(rest, next)
  end

  @doc """
  Encodes a 64-byte AOQ1 header with FNV-1a32 digest over `[0x00, 0x3C)`.
  Accepts epoch as an atom (`:genesis`, `:rotated1`, `:rotated2`, `:retired`) or integer code.
  """
  @spec encode_aoq1_header(map()) :: {:ok, binary()} | {:error, {:unknown_epoch, term()}}
  def encode_aoq1_header(%{
        epoch: epoch,
        key_id: key_id,
        frame_ordinal: frame_ordinal,
        seq: seq
      })
      when is_integer(key_id) and key_id >= 0 and
             is_integer(frame_ordinal) and frame_ordinal >= 0 and
             is_integer(seq) and seq >= 0 do
    case resolve_epoch_code(epoch) do
      {:ok, epoch_code} ->
        body =
          <<@aoq1_magic::unsigned-little-32, @aoq1_version::unsigned-little-16,
            epoch_code::unsigned-little-16, key_id::unsigned-little-64,
            frame_ordinal::unsigned-little-32, seq::unsigned-little-32, 0::size(36 * 8)>>

        digest = fnv1a32(body)
        {:ok, <<body::binary, digest::unsigned-little-32>>}

      {:error, _} = err ->
        err
    end
  end

  @doc "Decodes and verifies a 64-byte AOQ1 header prefix (zero-on-write, ignored-but-digest-covered-on-read reserved tail)."
  @spec decode_aoq1_header(binary()) :: {:ok, map()} | {:error, term()}
  def decode_aoq1_header(<<body::binary-size(60), digest::unsigned-little-32, _rest::binary>>) do
    <<magic::unsigned-little-32, version::unsigned-little-16, epoch_code::unsigned-little-16,
      key_id::unsigned-little-64, frame_ordinal::unsigned-little-32, seq::unsigned-little-32,
      _reserved::binary-size(36)>> = body

    computed = fnv1a32(body)

    cond do
      magic != @aoq1_magic ->
        {:error, {:bad_magic, magic}}

      version != @aoq1_version ->
        {:error, {:bad_version, version}}

      not Map.has_key?(@aoq_epoch_by_code, epoch_code) ->
        {:error, {:unknown_epoch, epoch_code}}

      digest != computed ->
        {:error, {:bad_digest, digest, computed}}

      true ->
        {:ok,
         %{
           magic: magic,
           version: version,
           epoch: Map.fetch!(@aoq_epoch_by_code, epoch_code),
           epoch_code: epoch_code,
           key_id: key_id,
           frame_ordinal: frame_ordinal,
           seq: seq,
           header_digest: digest
         }}
    end
  end

  def decode_aoq1_header(bin) when is_binary(bin) do
    {:error, {:bad_length, byte_size(bin), @aoq1_size_bytes}}
  end

  defp resolve_epoch_code(epoch) when is_atom(epoch) do
    case Map.fetch(@aoq_epochs, epoch) do
      {:ok, code} -> {:ok, code}
      :error -> {:error, {:unknown_epoch, epoch}}
    end
  end

  defp resolve_epoch_code(code) when is_integer(code) do
    if Map.has_key?(@aoq_epoch_by_code, code) do
      {:ok, code}
    else
      {:error, {:unknown_epoch, code}}
    end
  end

  defp resolve_epoch_code(other), do: {:error, {:unknown_epoch, other}}

  # ---------------------------------------------------------------------------
  # wire-shm API
  # ---------------------------------------------------------------------------

  @spec wire_shm_constants() :: map()
  def wire_shm_constants do
    %{
      magic: @wire_shm_magic,
      header_len: @wire_shm_header_len,
      book_len: @wire_shm_book_len,
      slot_len: @wire_shm_slot_len,
      max_payload: @wire_shm_max_payload,
      max_leased_slots: @wire_shm_max_leased_slots
    }
  end

  @doc "IEEE 802.3 CRC-32 (reflected poly `0xEDB8_8320`) matching `wire_shm::crc32_ieee`."
  @spec crc32_ieee(binary()) :: non_neg_integer()
  def crc32_ieee(data) when is_binary(data), do: :erlang.crc32(data)

  @doc "Byte offset for `ordinal` in a `wire-shm` ring of `capacity` slots."
  @spec wire_shm_slot_offset(non_neg_integer(), pos_integer()) :: non_neg_integer()
  def wire_shm_slot_offset(ordinal, capacity)
      when is_integer(ordinal) and ordinal >= 0 and is_integer(capacity) and capacity > 0 do
    @wire_shm_book_len + rem(ordinal, capacity) * @wire_shm_slot_len
  end

  @doc "Total segment size in bytes for a `wire-shm` ring of `capacity` slots."
  @spec wire_shm_segment_size(pos_integer()) :: pos_integer()
  def wire_shm_segment_size(capacity) when is_integer(capacity) and capacity > 0 do
    @wire_shm_book_len + capacity * @wire_shm_slot_len
  end

  @doc "Encodes the 4096-byte page-aligned `wire-shm` bookkeeping region."
  @spec encode_wire_shm_bookkeeping(non_neg_integer(), pos_integer()) :: binary()
  def encode_wire_shm_bookkeeping(next_ordinal, capacity)
      when is_integer(next_ordinal) and next_ordinal >= 0 and
             is_integer(capacity) and capacity > 0 do
    <<next_ordinal::unsigned-big-64, capacity::unsigned-big-32, 0::size(4084 * 8)>>
  end

  @doc "Decodes the 4096-byte `wire-shm` bookkeeping region."
  @spec decode_wire_shm_bookkeeping(binary()) ::
          {:ok, %{next_ordinal: non_neg_integer(), capacity: pos_integer()}}
          | {:error, term()}
  def decode_wire_shm_bookkeeping(
        <<next_ordinal::unsigned-big-64, capacity::unsigned-big-32, _pad::binary-size(4084)>>
      )
      when capacity > 0 do
    {:ok, %{next_ordinal: next_ordinal, capacity: capacity}}
  end

  def decode_wire_shm_bookkeeping(
        <<_next_ordinal::unsigned-big-64, 0::unsigned-big-32, _pad::binary-size(4084)>>
      ) do
    {:error, :zero_capacity}
  end

  def decode_wire_shm_bookkeeping(bin) when is_binary(bin) do
    {:error, {:bad_bookkeeping_length, byte_size(bin), @wire_shm_book_len}}
  end

  @doc "Encodes a `wire-shm` frame with 16B big-endian `WIR0` header + payload (max 4080B)."
  @spec encode_wire_shm_frame(binary(), non_neg_integer()) ::
          {:ok, binary()} | {:error, {:frame_too_large, non_neg_integer(), pos_integer()}}
  def encode_wire_shm_frame(payload, ordinal)
      when is_binary(payload) and is_integer(ordinal) and ordinal >= 0 do
    len = byte_size(payload)

    if len <= @wire_shm_max_payload do
      crc = crc32_ieee(payload)

      header =
        <<@wire_shm_magic::unsigned-big-32, crc::unsigned-big-32, len::unsigned-big-32,
          ordinal::unsigned-big-32>>

      {:ok, <<header::binary, payload::binary>>}
    else
      {:error, {:frame_too_large, len, @wire_shm_max_payload}}
    end
  end

  @doc "Decodes and verifies a `wire-shm` frame against `expected_ordinal` and IEEE CRC-32."
  @spec decode_wire_shm_frame(binary(), non_neg_integer()) ::
          {:ok, %{ordinal: non_neg_integer(), crc32: non_neg_integer(), payload: binary()}}
          | {:error, term()}
  def decode_wire_shm_frame(
        <<magic::unsigned-big-32, crc::unsigned-big-32, len::unsigned-big-32,
          ordinal::unsigned-big-32, rest::binary>>,
        expected_ordinal
      )
      when is_integer(expected_ordinal) and expected_ordinal >= 0 do
    cond do
      magic != @wire_shm_magic ->
        {:error, {:bad_magic, magic}}

      len > @wire_shm_max_payload ->
        {:error, {:frame_too_large, len, @wire_shm_max_payload}}

      byte_size(rest) < len ->
        {:error, {:truncated_payload, byte_size(rest), len}}

      ordinal != expected_ordinal ->
        {:error, {:stale_ordinal, expected_ordinal, ordinal}}

      true ->
        <<payload::binary-size(^len), _trailing::binary>> = rest
        computed = crc32_ieee(payload)

        if computed == crc do
          {:ok, %{ordinal: ordinal, crc32: crc, payload: payload}}
        else
          {:error, {:crc_mismatch, crc, computed}}
        end
    end
  end

  def decode_wire_shm_frame(bin, _expected_ordinal) when is_binary(bin) do
    {:error, {:truncated_header, byte_size(bin), @wire_shm_header_len}}
  end
end
