defmodule Smalt.Cgap.BridgeTest do
  use ExUnit.Case, async: true

  alias Smalt.Cgap.Bridge

  describe "cgap-beam aq_quic 1350B framing and NIF contract" do
    test "exposes exact NIF ABI and aq_quic exports" do
      abi = Bridge.nif_abi()
      assert abi.module == :cgap_beam
      assert abi.major == 2
      assert abi.minor == 17
      assert abi.min_erts == "erts-14.0"
      assert abi.vm_variant == "beam.vanilla"
      assert abi.nif_count == 38

      assert Bridge.quic_mtu() == 1350
      assert Bridge.aq_alpn() == "aoq/1"
      assert Bridge.dirty_io_bound_default() == 64
      assert Bridge.dirty_io_refusal() == :dirty_io_bound_refused

      exports = Bridge.aq_quic_nif_exports()
      assert length(exports) == 11
      assert {:aq_quic_open, 2} in exports
      assert {:aq_quic_connect, 3} in exports
      assert {:aq_quic_send, 2} in exports
      assert {:aq_quic_recv, 2} in exports
      assert {:aq_quic_stream_close, 1} in exports
    end

    test "enforces 1350-byte QUIC datagram MTU and chunks larger payloads" do
      exact = :binary.copy(<<0xAA>>, 1350)
      assert {:ok, ^exact} = Bridge.frame_quic_datagram(exact)

      oversized = :binary.copy(<<0xBB>>, 1351)
      assert {:error, {:quic_frame_too_large, 1351, 1350}} = Bridge.frame_quic_datagram(oversized)

      payload = :binary.copy(<<0xCC>>, 3000)
      chunks = Bridge.chunk_quic_frames(payload)
      assert Enum.map(chunks, &byte_size/1) == [1350, 1350, 300]
      assert IO.iodata_to_binary(chunks) == payload
      assert Bridge.chunk_quic_frames(<<>>) == []
    end

    test "validates ALPN aoq/1 and refuses foreign protocols" do
      assert :ok == Bridge.validate_alpn("aoq/1")
      assert {:error, {:unsupported_alpn, "h2"}} == Bridge.validate_alpn("h2")
      assert {:error, {:unsupported_alpn, ""}} == Bridge.validate_alpn("")
    end
  end

  describe "cgap-aoq AOQ1 header codec and framing constants" do
    test "exposes exact AOQ1 constants and epoch codes" do
      assert Bridge.aoq1_magic() == 0x414F_5131
      assert Bridge.aoq1_version() == 3
      assert Bridge.aoq1_size_bytes() == 64

      framing = Bridge.aoq_framing_constants()
      assert framing.continuation == 0xFFFF_FFFF
      assert framing.eos == 0x0000_0000
      assert framing.meta_span_w64 == 120
      assert framing.meta_span_w8 == 64
      assert framing.tag_bytes == 16
      assert framing.pad_bytes == 56
      assert framing.eos_bytes == 8
      assert framing.scratch_bytes == 136

      epochs = Bridge.aoq_epochs()
      assert epochs == %{genesis: 0, rotated1: 1, rotated2: 2, retired: 65_535}
    end

    test "computes standard FNV-1a32 vectors" do
      assert Bridge.fnv1a32("") == 0x811C_9DC5
      assert Bridge.fnv1a32("a") == 0xE40C_292C
      assert Bridge.fnv1a32("foobar") == 0xBF9C_F968
    end

    test "round-trips 64-byte AOQ1 header and detects corruption" do
      {:ok, raw} =
        Bridge.encode_aoq1_header(%{
          epoch: :rotated1,
          key_id: 0x0102_0304_0506_0708,
          frame_ordinal: 42,
          seq: 7
        })

      assert byte_size(raw) == 64

      {:ok, decoded} = Bridge.decode_aoq1_header(raw)
      assert decoded.magic == 0x414F_5131
      assert decoded.version == 3
      assert decoded.epoch == :rotated1
      assert decoded.epoch_code == 1
      assert decoded.key_id == 0x0102_0304_0506_0708
      assert decoded.frame_ordinal == 42
      assert decoded.seq == 7

      # Flip one bit in the digest -> bad_digest
      <<prefix::binary-size(60), digest::unsigned-little-32>> = raw
      corrupted = <<prefix::binary, Bitwise.bxor(digest, 1)::unsigned-little-32>>
      assert {:error, {:bad_digest, _, _}} = Bridge.decode_aoq1_header(corrupted)

      # Unknown epoch refused on encode
      assert {:error, {:unknown_epoch, 99}} =
               Bridge.encode_aoq1_header(%{epoch: 99, key_id: 1, frame_ordinal: 0, seq: 0})

      # Bad length (< 64B) refused on decode
      assert {:error, {:bad_length, 10, 64}} = Bridge.decode_aoq1_header(<<0::80>>)

      # Buffer > 64B decodes leading 64-byte header prefix
      assert {:ok, ^decoded} = Bridge.decode_aoq1_header(<<raw::binary, "trailing-payload">>)

      # Non-zero reserved tail with valid FNV-1a32 digest is accepted (IPC1 zero-on-write, ignored-on-read)
      <<head24::binary-size(24), _zeros::binary-size(36), _old_digest::unsigned-little-32>> = raw
      nz_body = <<head24::binary, 0xAB, 0::size(35 * 8)>>
      nz_digest = Bridge.fnv1a32(nz_body)
      nz_raw = <<nz_body::binary, nz_digest::unsigned-little-32>>
      assert {:ok, nz_decoded} = Bridge.decode_aoq1_header(nz_raw)
      assert nz_decoded.header_digest == nz_digest
      assert nz_decoded.epoch == :rotated1
    end
  end

  describe "wire-shm WIR0 frame codec and ring layout" do
    test "exposes exact wire-shm constants and ring offset arithmetic" do
      c = Bridge.wire_shm_constants()
      assert c.magic == 0x5749_5230
      assert c.header_len == 16
      assert c.book_len == 4096
      assert c.slot_len == 4096
      assert c.max_payload == 4080
      assert c.max_leased_slots == 64

      assert Bridge.wire_shm_segment_size(16) == 4096 + 16 * 4096
      assert Bridge.wire_shm_slot_offset(0, 16) == 4096
      assert Bridge.wire_shm_slot_offset(1, 16) == 8192
      assert Bridge.wire_shm_slot_offset(16, 16) == 4096
      assert Bridge.wire_shm_slot_offset(17, 16) == 8192
    end

    test "round-trips 4096-byte bookkeeping region" do
      book = Bridge.encode_wire_shm_bookkeeping(123, 64)
      assert byte_size(book) == 4096
      assert {:ok, %{next_ordinal: 123, capacity: 64}} = Bridge.decode_wire_shm_bookkeeping(book)

      assert {:error, {:bad_bookkeeping_length, 12, 4096}} =
               Bridge.decode_wire_shm_bookkeeping(<<0::96>>)
    end

    test "round-trips WIR0 frame with IEEE CRC-32 and enforces ordinal/CRC/size bounds" do
      # Standard IEEE 802.3 CRC-32 check value for "123456789"
      assert Bridge.crc32_ieee("123456789") == 0xCBF4_3926

      payload = "smalt-cgap-wire-shm-payload"
      {:ok, frame} = Bridge.encode_wire_shm_frame(payload, 9)
      assert byte_size(frame) == 16 + byte_size(payload)

      {:ok, decoded} = Bridge.decode_wire_shm_frame(frame, 9)
      assert decoded.ordinal == 9
      assert decoded.payload == payload
      assert decoded.crc32 == Bridge.crc32_ieee(payload)

      # Stale ordinal refused
      assert {:error, {:stale_ordinal, 10, 9}} = Bridge.decode_wire_shm_frame(frame, 10)

      # Corrupted payload refused via CRC mismatch
      <<hdr::binary-size(16), first, rest::binary>> = frame
      bad_crc_frame = <<hdr::binary, Bitwise.bxor(first, 0xFF), rest::binary>>
      assert {:error, {:crc_mismatch, _, _}} = Bridge.decode_wire_shm_frame(bad_crc_frame, 9)

      # Oversized payload (> 4080B) refused
      too_big = :binary.copy(<<0x11>>, 4081)
      assert {:error, {:frame_too_large, 4081, 4080}} = Bridge.encode_wire_shm_frame(too_big, 0)
    end
  end

  describe "cross-language golden vectors (Rust cgap <-> Go arcus <-> Elixir)" do
    test "WIR0 positive and negative golden vectors match cgap wire-shm and arcus ringbuf" do
      # Positive vectors from cgap/crates/wire-shm/tests/fixtures/wir0_golden.txt
      # (identical copy of arcus/internal/ringbuf/testdata/wir0_golden.txt)
      pos_vectors = [
        {"empty", 0, <<>>, "57495230000000000000000000000000"},
        {"known_vector", 1, "123456789", "57495230cbf439260000000900000001"},
        {"min1", 2, <<0x00>>, "57495230d202ef8d0000000100000002"},
        {"max4080_0xA5", 3, :binary.copy(<<0xA5>>, 4080), "57495230fc5c9f7700000ff000000003"},
        {"wrap_slot3", 7, "wrap-payload", "57495230fefc2b510000000c00000007"},
        {"wrap_slot0", 12, "wrap-slot-zero", "57495230632baf7d0000000e0000000c"}
      ]

      for {_name, ordinal, payload, want_hdr_hex} <- pos_vectors do
        want_hdr = Base.decode16!(want_hdr_hex, case: :lower)
        {:ok, frame} = Bridge.encode_wire_shm_frame(payload, ordinal)
        assert <<^want_hdr::binary-size(16), ^payload::binary>> = frame

        {:ok, decoded} = Bridge.decode_wire_shm_frame(frame, ordinal)
        assert decoded.ordinal == ordinal
        assert decoded.payload == payload
      end

      # Negative vectors from wir0_golden.txt
      bad_magic =
        Base.decode16!("a8495230ed6a9fdc0000000e00000000", case: :lower) <> "tamper-payload"

      assert {:error, {:bad_magic, 0xA849_5230}} = Bridge.decode_wire_shm_frame(bad_magic, 0)

      crc_flip =
        Base.decode16!("574952301cc1f29c0000001100000000", case: :lower) <> "brc-court-payload"

      assert {:error, {:crc_mismatch, 0x1CC1_F29C, _}} = Bridge.decode_wire_shm_frame(crc_flip, 0)

      stale_ordinal =
        Base.decode16!("574952307a6c86f10000000300000001", case: :lower) <> "one"

      assert {:error, {:stale_ordinal, 5, 1}} = Bridge.decode_wire_shm_frame(stale_ordinal, 5)

      len_overflow = Base.decode16!("574952300000000000000ff100000003", case: :lower)

      assert {:error, {:frame_too_large, 4081, 4080}} =
               Bridge.decode_wire_shm_frame(len_overflow, 3)
    end

    test "AOQ1 v3 genesis golden vector matches cgap-aoq aoq_v3_golden_bytes_fixture" do
      # Committed 65-byte golden frame (64B header + 1B StreamType 0x00 body)
      golden_hex =
        "31514F41030000000807060504030201070000002A0000000000000000000000" <>
          "000000000000000000000000000000000000000000000000000000004DDD780B00"

      golden = Base.decode16!(golden_hex, case: :upper)
      assert byte_size(golden) == 65
      <<want_header::binary-size(64), 0x00>> = golden

      {:ok, encoded} =
        Bridge.encode_aoq1_header(%{
          epoch: :genesis,
          key_id: 0x0102_0304_0506_0708,
          frame_ordinal: 7,
          seq: 42
        })

      assert encoded == want_header

      {:ok, decoded} = Bridge.decode_aoq1_header(golden)
      assert decoded.magic == 0x414F_5131
      assert decoded.version == 3
      assert decoded.epoch == :genesis
      assert decoded.epoch_code == 0
      assert decoded.key_id == 0x0102_0304_0506_0708
      assert decoded.frame_ordinal == 7
      assert decoded.seq == 42
      assert decoded.header_digest == 0x0B78_DD4D
    end

    test "AOD0 64-byte LE header and StringTable digest match arcus internal/aod golden vector" do
      # Canonical StringTable entries from arcus/internal/aod/aod_test.go TestCrossLanguageAOD0GoldenVector
      entries = ["", "svc/ledger", "tx.latency.us", "env=prod"]

      want_digest =
        entries
        |> Enum.map(fn s -> <<byte_size(s)::unsigned-32-little, s::binary>> end)
        |> then(&:crypto.hash(:sha256, &1))

      assert Smalt.Storage.AOD.table_digest(entries) == want_digest

      records = [%{entity: "svc/ledger", metric: "tx.latency.us", value: 123.75, seq: 42}]
      {:ok, bin} = Smalt.Storage.AOD.encode(records, string_table: entries)

      <<header::binary-size(64), payload::binary>> = bin
      want_crc = :erlang.crc32(payload)

      want_header =
        <<"AOD0", 1::unsigned-16-little, 1::unsigned-16-little, 1::unsigned-64-little,
          want_digest::binary-size(32), want_crc::unsigned-32-little, 0::96>>

      assert header == want_header

      {:ok, decoded} = Smalt.Storage.AOD.decode(bin)
      assert decoded.magic == "AOD0"
      assert decoded.version == 1
      assert decoded.flags == 1
      assert decoded.format == :kv_map
      assert decoded.record_count == 1
      assert decoded.table_digest == want_digest
      assert decoded.payload_crc32 == want_crc
      assert decoded.records == [%{"seq" => 42, "value" => 123.75}]

      # 1-bit tamper refusals on magic, version, and payload CRC
      <<b0, rest0::binary>> = bin

      assert {:error, :invalid_magic} =
               Smalt.Storage.AOD.decode(<<Bitwise.bxor(b0, 1), rest0::binary>>)

      <<p4::binary-size(4), b4, rest4::binary>> = bin

      assert {:error, :unsupported_version} =
               Smalt.Storage.AOD.decode(<<p4::binary, Bitwise.bxor(b4, 1), rest4::binary>>)

      <<p48::binary-size(48), b48, rest48::binary>> = bin

      assert {:error, :checksum_mismatch} =
               Smalt.Storage.AOD.decode(<<p48::binary, Bitwise.bxor(b48, 1), rest48::binary>>)
    end
  end
end
