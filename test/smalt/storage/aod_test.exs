defmodule Smalt.Storage.AODTest do
  use ExUnit.Case, async: true

  alias Smalt.Storage.AOD
  alias Smalt.Storage.AOD.{NamedRecord, Record, StringTable}

  describe "encode/1 and decode/1 (backwards-compatible KV maps)" do
    test "writes AOD0 header and strips string values from records" do
      records = [
        %{id: 1, amount: 4200, ratio: 0.75, active: true, name: "Secret Corp", notes: "PII"},
        %{id: 2, amount: -50, active: false, memo: nil, email: "ada@example.com"}
      ]

      assert {:ok, bin} = AOD.encode(records)
      expected_digest = AOD.table_digest([""])

      assert <<"AOD0", 1::unsigned-16-little, 1::unsigned-16-little, 2::unsigned-64-little,
               ^expected_digest::binary-size(32), crc32::unsigned-32-little, 0::96,
               payload::binary>> = bin

      assert crc32 == :erlang.crc32(payload)

      # Verify stripped strings do not appear anywhere in the binary
      refute :binary.match(bin, "Secret Corp") != :nomatch
      refute :binary.match(bin, "PII") != :nomatch
      refute :binary.match(bin, "ada@example.com") != :nomatch

      assert {:ok, decoded} = AOD.decode(bin)
      assert decoded.magic == "AOD0"
      assert decoded.version == 1
      assert decoded.record_count == 2
      assert decoded.table_digest == expected_digest
      assert decoded.payload_crc32 == crc32

      assert decoded.records == [
               %{"id" => 1, "amount" => 4200, "ratio" => 0.75, "active" => true},
               %{"id" => 2, "amount" => -50, "active" => false, "memo" => nil}
             ]
    end

    test "round-trips empty record list with 64-byte LE header" do
      assert {:ok, bin} = AOD.encode([])
      assert byte_size(bin) == 64
      expected_digest = AOD.table_digest([""])
      empty_crc = :erlang.crc32(<<>>)

      assert <<"AOD0", 1::unsigned-16-little, 1::unsigned-16-little, 0::unsigned-64-little,
               ^expected_digest::binary-size(32), ^empty_crc::unsigned-32-little, 0::96>> = bin

      assert {:ok,
              %{
                magic: "AOD0",
                flags: 1,
                record_count: 0,
                table_digest: ^expected_digest,
                payload_crc32: ^empty_crc,
                records: []
              }} = AOD.decode(bin)

      # Empty list with explicit flags: 0 routes to fixed64
      assert {:ok, fixed_empty} = AOD.encode([], flags: 0)

      assert <<"AOD0", 1::unsigned-16-little, 0::unsigned-16-little, 0::unsigned-64-little,
               ^expected_digest::binary-size(32), ^empty_crc::unsigned-32-little, 0::96>> =
               fixed_empty

      assert {:ok, %{format: :fixed64, flags: 0, records: []}} = AOD.decode(fixed_empty)
    end

    test "refuses KV-map encode with flags: 0 and refuses decoding KV-map payload stamped with flags: 0" do
      assert {:error, {:unsupported_flags, 0}} = AOD.encode([%{id: 1}], flags: 0)

      {:ok, kv_bin} = AOD.encode([%{id: 1, val: 99}])
      <<prefix6::binary-size(6), 1::unsigned-16-little, rest::binary>> = kv_bin
      forged_fixed_hdr = <<prefix6::binary, 0::unsigned-16-little, rest::binary>>
      assert {:error, err} = AOD.decode(forged_fixed_hdr)
      assert err in [:truncated, :unaligned_input]
    end

    test "rejects invalid magic, truncated payloads, corrupted CRC-32, non-zero reserved, and oversized record count" do
      assert {:error, :invalid_magic} = AOD.decode(<<"BAD0", 0::480>>)
      assert {:error, :invalid_magic} = AOD.decode(<<0x9F, 0x1A, 0xC4, 0x01, 0::480>>)
      assert {:error, :truncated} = AOD.decode(<<"AOD0">>)

      assert {:ok, bin} = AOD.encode([%{id: 1, val: 99}])
      <<header::binary-size(64), first_byte, rest::binary>> = bin
      corrupted = <<header::binary, Bitwise.bxor(first_byte, 0xFF), rest::binary>>
      assert {:error, :checksum_mismatch} = AOD.decode(corrupted)

      # Non-zero reserved bytes at [52..64) must be refused
      <<prefix52::binary-size(52), _res::binary-size(12), payload::binary>> = bin
      non_zero_res = <<prefix52::binary, 1::unsigned-96-little, payload::binary>>
      assert {:error, :non_zero_reserved} = AOD.decode(non_zero_res)

      # Record count exceeding @max_record_count (16_777_216) must be refused
      oversized_hdr =
        <<"AOD0", 1::unsigned-16-little, 0::unsigned-16-little, 16_777_217::unsigned-64-little,
          AOD.table_digest([""])::binary-size(32), :erlang.crc32(<<>>)::unsigned-32-little,
          0::96>>

      assert {:error, :record_count_exceeded} = AOD.decode(oversized_hdr)

      # Unsupported flags must be refused
      bad_flags_hdr =
        <<"AOD0", 1::unsigned-16-little, 2::unsigned-16-little, 0::unsigned-64-little,
          AOD.table_digest([""])::binary-size(32), :erlang.crc32(<<>>)::unsigned-32-little,
          0::96>>

      assert {:error, {:unsupported_flags, 2}} = AOD.decode(bad_flags_hdr)
    end
  end

  describe "StringTable" do
    test "reserves ID 0 for empty string, interns deterministically, and matches SHA-256 digest" do
      t0 = AOD.new_string_table()
      assert %StringTable{} = t0
      assert {:ok, ""} = AOD.resolve(t0, 0)
      assert :error = AOD.resolve(t0, 1)
      assert :error = AOD.resolve(t0, -1)
      assert AOD.string_table_entries(t0) == [""]

      {t1, id0} = AOD.intern(t0, "")
      assert id0 == 0
      assert t1 == t0

      {t2, id1} = AOD.intern(t1, "svc/ledger")
      {t3, id2} = AOD.intern(t2, "tx.latency.us")
      {t4, id3} = AOD.intern(t3, "env=prod")
      {t5, id1_again} = AOD.intern(t4, "svc/ledger")

      assert {id1, id2, id3, id1_again} == {1, 2, 3, 1}
      assert t5 == t4
      assert AOD.string_table_entries(t4) == ["", "svc/ledger", "tx.latency.us", "env=prod"]
      assert {:ok, "tx.latency.us"} = AOD.resolve(t4, 2)
      assert :error = AOD.resolve(t4, 4)

      assert AOD.table_digest(t4) ==
               AOD.table_digest(["", "svc/ledger", "tx.latency.us", "env=prod"])
    end
  end

  describe "encode_fixed/2, decode_fixed/1, encode_named/2, and decode_named/2" do
    test "cross-repo Arcus AOD0 128-byte golden vector matches byte-for-byte" do
      # Exact mirror of arcus/internal/aod/aod_test.go TestCrossLanguageAOD0GoldenVector
      entries = ["", "svc/ledger", "tx.latency.us", "env=prod"]

      want_digest =
        entries
        |> Enum.map(fn s -> <<byte_size(s)::unsigned-32-little, s::binary>> end)
        |> then(&:crypto.hash(:sha256, &1))

      want_payload =
        <<1::unsigned-32-little, 2::unsigned-32-little, 3::unsigned-32-little,
          5::unsigned-32-little, 1_735_689_600_000_000_000::signed-64-little,
          123.75::float-64-little, 42::unsigned-64-little, 0xDE, 0xAD, 0xBE, 0xEF, 0::160>>

      assert byte_size(want_payload) == 64
      want_crc = :erlang.crc32(want_payload)

      want_header =
        <<"AOD0", 1::unsigned-16-little, 0::unsigned-16-little, 1::unsigned-64-little,
          want_digest::binary-size(32), want_crc::unsigned-32-little, 0::96>>

      want_golden = <<want_header::binary, want_payload::binary>>
      assert byte_size(want_golden) == 128

      input = [
        %NamedRecord{
          entity: "svc/ledger",
          metric: "tx.latency.us",
          tag: "env=prod",
          flags: 0x00000005,
          timestamp: 1_735_689_600_000_000_000,
          value: 123.75,
          seq: 42,
          aux: <<0xDE, 0xAD, 0xBE, 0xEF, 0::160>>
        }
      ]

      assert {:ok, bin, tbl} = AOD.encode_named(AOD.new_string_table(), input)
      assert bin == want_golden
      assert AOD.table_digest(tbl) == want_digest
      assert AOD.string_table_entries(tbl) == entries

      # Decode strictly as fixed64 and via generic decode/1
      assert {:ok, fixed_decoded} = AOD.decode_fixed(bin)
      assert fixed_decoded.format == :fixed64
      assert fixed_decoded.flags == 0
      assert fixed_decoded.record_count == 1
      assert fixed_decoded.table_digest == want_digest
      assert fixed_decoded.payload_crc32 == want_crc

      assert [
               %Record{
                 entity_id: 1,
                 metric_id: 2,
                 tag_id: 3,
                 flags: 5,
                 timestamp: 1_735_689_600_000_000_000,
                 value: 123.75,
                 seq: 42,
                 aux: <<0xDE, 0xAD, 0xBE, 0xEF, 0::160>>
               }
             ] = fixed_decoded.records

      assert {:ok, generic_decoded} = AOD.decode(bin)
      assert generic_decoded.format == :fixed64
      assert generic_decoded.records == fixed_decoded.records

      # Hydrate back to NamedRecord structs
      assert {:ok, named_decoded} = AOD.decode_named(bin, tbl)
      assert named_decoded.records == input

      # Verify zero raw strings leak into binary
      for s <- ["svc/ledger", "tx.latency.us", "env=prod"] do
        refute :binary.match(bin, s) != :nomatch
      end

      # 1-bit tamper refusals matching Arcus
      <<b0, r0::binary>> = bin
      assert {:error, :invalid_magic} = AOD.decode_fixed(<<Bitwise.bxor(b0, 1), r0::binary>>)

      <<p4::binary-size(4), b4, r4::binary>> = bin

      assert {:error, :unsupported_version} =
               AOD.decode_fixed(<<p4::binary, Bitwise.bxor(b4, 1), r4::binary>>)

      <<p48::binary-size(48), b48, r48::binary>> = bin

      assert {:error, :checksum_mismatch} =
               AOD.decode_fixed(<<p48::binary, Bitwise.bxor(b48, 1), r48::binary>>)

      <<p64::binary-size(64), b64, r64::binary>> = bin

      assert {:error, :checksum_mismatch} =
               AOD.decode_fixed(<<p64::binary, Bitwise.bxor(b64, 1), r64::binary>>)
    end

    test "encode_named/2 determinism and decode_named/2 adversarial refusals" do
      input = [
        %NamedRecord{
          entity: "tenant-alpha",
          metric: "cpu.p99",
          tag: "region=us-west-2",
          flags: 1,
          timestamp: -1_000,
          value: 42.5,
          seq: 1,
          aux: <<1, 2, 3, 4, 0::160>>
        },
        %NamedRecord{
          entity: "tenant-alpha",
          metric: "mem.rss",
          tag: "",
          flags: 0,
          timestamp: 0,
          value: 0.0,
          seq: 2
        }
      ]

      assert {:ok, bin1, tbl1} = AOD.encode_named(AOD.new_string_table(), input)
      assert {:ok, bin2, _tbl2} = AOD.encode_named(input)
      assert bin1 == bin2
      assert byte_size(bin1) == 64 + 2 * 64

      # Mismatched StringTable -> :table_digest_mismatch
      other_tbl = AOD.new_string_table() |> then(fn t -> elem(AOD.intern(t, "other"), 0) end)
      assert {:error, :table_digest_mismatch} = AOD.decode_named(bin1, other_tbl)

      # Forged binary with matching digest for tbl1 but out-of-range string ID -> :unknown_string_id
      forged_rec = %Record{entity_id: 999, metric_id: 0, tag_id: 0, seq: 1}
      {:ok, forged_bin} = AOD.encode_fixed([forged_rec], table_digest: AOD.table_digest(tbl1))
      assert {:error, :unknown_string_id} = AOD.decode_named(forged_bin, tbl1)
    end

    test "decode_fixed/1 handles non-finite IEEE-754 bits and rejects malformed streams" do
      nan_bits = 0x7FF8_0000_0000_0001
      rec = %Record{entity_id: 0, metric_id: 0, tag_id: 0, value: {:non_finite, nan_bits}, seq: 7}
      assert {:ok, bin} = AOD.encode_fixed([rec])
      assert {:ok, decoded} = AOD.decode_fixed(bin)
      assert [^rec] = decoded.records

      # Truncated fixed payload
      assert {:error, :truncated} = AOD.decode_fixed(binary_part(bin, 0, 100))

      # Unaligned trailing byte
      assert {:error, :unaligned_input} = AOD.decode_fixed(<<bin::binary, 0x00>>)

      # Non-zero reserved
      <<p52::binary-size(52), _::binary-size(12), payload::binary>> = bin

      assert {:error, :non_zero_reserved} =
               AOD.decode_fixed(<<p52::binary, 1::96, payload::binary>>)

      # Invalid aux size on encode_fixed
      assert {:error, :invalid_record} = AOD.encode_fixed([%{aux: <<1, 2, 3>>}])
    end
  end

  describe "write_file/3 atomic persistence and read_file/1" do
    test "persists and reads .aod file atomically without leaving temp files" do
      dir =
        Path.join(System.tmp_dir!(), "smalt_aod_atomic_#{System.unique_integer([:positive])}")

      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf(dir) end)

      path = Path.join(dir, "ledger.aod")
      records = [%{seq: 10, score: 99.5, label: "stripped-label"}]

      assert :ok = AOD.write_file(path, records)
      assert {:ok, decoded} = AOD.read_file(path)
      assert decoded.magic == "AOD0"
      assert decoded.records == [%{"seq" => 10, "score" => 99.5}]
      assert File.ls!(dir) == ["ledger.aod"]

      # Failed write_file does not clobber existing file or leave temp files
      assert {:error, {:unsupported_value_type, {:bad, :tuple}}} =
               AOD.write_file(path, [%{bad: {:bad, :tuple}}])

      assert File.ls!(dir) == ["ledger.aod"]
      assert {:ok, unchanged} = AOD.read_file(path)
      assert unchanged.records == [%{"seq" => 10, "score" => 99.5}]
    end
  end

  describe "identify_format/1 and inspect_envelope/1 (AOD0 + FMAM 0x9F1AC401)" do
    test "identifies and inspects AOD0 streams" do
      {:ok, bin} = AOD.encode([%{seq: 1}])
      assert {:ok, :aod0_stream} = AOD.identify_format(bin)

      assert {:ok, info} = AOD.inspect_envelope(bin)
      assert info.format == :aod0_stream
      assert info.magic == "AOD0"
      assert info.version == 1
      assert info.record_count == 1
      assert info.byte_size == byte_size(bin)

      assert {:error, :truncated} = AOD.identify_format(<<"AOD0", 0::16>>)
      assert {:error, :invalid_magic} = AOD.identify_format(<<"NOPE", 0::512>>)
    end

    test "identifies, verifies, and enforces zero-string & structural laws on 0x9F1AC401 envelopes" do
      envelope = build_valid_affidavit_envelope(0)
      assert byte_size(envelope) == 416

      assert {:ok, :fmam_affidavit} = AOD.identify_format(envelope)
      assert {:ok, inspected} = AOD.inspect_envelope(envelope)
      assert inspected.format == :fmam_affidavit
      assert inspected.flags == 0
      assert inspected.buffer_count == 0
      assert inspected.trailer_offset == 64
      assert inspected.byte_size == 416
      assert inspected.directory == []

      # Envelope with 1 directory entry + 64B-aligned zero-padded data page
      envelope_with_dir = build_valid_affidavit_envelope(1)
      assert {:ok, :fmam_affidavit} = AOD.identify_format(envelope_with_dir)
      assert {:ok, dir_inspected} = AOD.inspect_envelope(envelope_with_dir)
      assert dir_inspected.buffer_count == 1
      assert length(dir_inspected.directory) == 1

      assert [%{byte_offset: 128, byte_length: 64}] =
               Enum.map(dir_inspected.directory, &Map.take(&1, [:byte_offset, :byte_length]))

      # Truncated (< 416B) refused
      assert {:error, :truncated} = AOD.identify_format(binary_part(envelope, 0, 415))
      assert {:error, :truncated} = AOD.inspect_envelope(binary_part(envelope, 0, 415))

      # Printable 4-byte ASCII run refused even when legacy 0x9F1AC401 digest & seal are recomputed!
      ascii_envelope = build_ascii_tainted_affidavit_envelope()
      assert {:error, :printable_ascii_run} = AOD.identify_format(ascii_envelope)
      assert {:error, :printable_ascii_run} = AOD.inspect_envelope(ascii_envelope)

      # Non-zero reserved word at [20..24) refused (zero-ASCII-run so reserved check triggers)
      bad_res_env = build_non_zero_reserved_affidavit_envelope()
      assert {:error, :non_zero_reserved} = AOD.inspect_envelope(bad_res_env)

      # Tampered payload digest refused
      <<p24::binary-size(24), b24, rest_env::binary>> = envelope
      tampered_payload = <<p24::binary, Bitwise.bxor(b24, 0x80), rest_env::binary>>
      assert {:error, :digest_mismatch} = AOD.inspect_envelope(tampered_payload)

      # Tampered PQC seal refused (flip zero-padding byte inside pqc_seal[32..] -> 0x80, never ASCII)
      <<payload_part::binary-size(64), shadow_part::binary-size(352)>> = envelope
      <<shadow_head::binary-size(136), seal_pad0, seal_rest::binary>> = shadow_part

      bad_seal_env =
        <<payload_part::binary, shadow_head::binary, Bitwise.bxor(seal_pad0, 0x80),
          seal_rest::binary>>

      assert {:error, :pqc_seal_failure} = AOD.inspect_envelope(bad_seal_env)
    end

    test "seal_affidavit/2 + aod_trust_root/0 round-trips 0-buffer 416B and multi-buffer envelopes" do
      root = AOD.aod_trust_root()
      assert byte_size(root) == 32

      assert {:ok, env0} = AOD.seal_affidavit()
      assert byte_size(env0) == 416
      assert {:ok, info0} = AOD.inspect_envelope(env0)
      assert info0.format == :fmam_affidavit
      assert info0.buffer_count == 0
      assert info0.trailer_offset == 64
      assert info0.ontology_hash == root

      page1 = :binary.copy(<<0x81>>, 16)
      page2 = :binary.copy(<<0x82>>, 64)
      assert {:ok, env2} = AOD.seal_affidavit([page1, page2])
      assert {:ok, info2} = AOD.inspect_envelope(env2)
      assert info2.buffer_count == 2

      assert [%{byte_offset: 128, byte_length: 16}, %{byte_offset: 192, byte_length: 64}] =
               Enum.map(info2.directory, &Map.take(&1, [:byte_offset, :byte_length]))
    end

    test "refuses malformed Layer-2 directory, slack bytes, digest mismatch, and non-zero inter-page padding" do
      # 1. buffer_count == 0 with slack bytes (trailer_offset != 64)
      slack_env = build_slack_zero_buffer_envelope()
      assert {:error, :bounds_or_slack} = AOD.inspect_envelope(slack_env)

      # 2. Malformed directory cases on sealed 1-buffer envelope
      page = :binary.copy(<<0x81>>, 16)
      {:ok, valid} = AOD.seal_affidavit([page])

      <<_hdr::binary-size(64), _entry::binary-size(32), _dir_pad::binary-size(32), _rest::binary>> =
        valid

      # 2a. Non-zero inter-page padding [144..192)
      bad_pad = put_byte_and_reseal(valid, 150, 0x80)
      assert {:error, :non_zero_padding} = AOD.inspect_envelope(bad_pad)

      # 2b. Directory page_digest_lo mismatch while outer payload_digest & seal match
      bad_page_lo = put_byte_and_reseal(valid, 80, Bitwise.bxor(:binary.at(valid, 80), 0x80))
      assert {:error, :digest_mismatch} = AOD.inspect_envelope(bad_page_lo)

      # 2c. OOB byte_length (exceeds trailer_offset) while outer payload_digest & seal match
      bad_len = replace_bytes_and_reseal(valid, 72, <<200::unsigned-64-little>>)
      assert {:error, :bounds_or_slack} = AOD.inspect_envelope(bad_len)

      # 2d. byte_offset != cursor (e.g., 192 instead of 128) while outer payload_digest & seal match
      bad_off = replace_bytes_and_reseal(valid, 64, <<192::unsigned-64-little>>)
      assert {:error, :bounds_or_slack} = AOD.inspect_envelope(bad_off)
    end
  end

  # --- Helpers for legacy FMAM 0x9F1AC401 envelope fixtures (uses OTP :crypto.hash(:sha512, ...) leading 32 bytes to match lib/smalt/storage/aod.ex; not SHA-512 ABI v2) ---

  defp build_valid_affidavit_envelope(0) do
    ontology_hash = :binary.copy(<<0x81>>, 32)
    lease_nullifier = :binary.copy(<<0x82>>, 32)
    folded_receipt = :binary.copy(<<0x83>>, 32)

    {header, payload_digest} =
      Enum.find_value(0..10_000, fn salt ->
        row_count = Bitwise.bor(0x8080_8080_8080_8000, salt)

        hdr =
          <<0x9F, 0x1A, 0xC4, 0x01, 0::unsigned-32-little, row_count::unsigned-64-little,
            0::unsigned-32-little, 0::unsigned-32-little, ontology_hash::binary-size(32),
            64::unsigned-64-little>>

        pd = sha512_prefix32(hdr)

        if not has_ascii_run_4?(hdr) and not has_ascii_run_4?(pd) do
          {hdr, pd}
        end
      end)

    build_shadow_and_concat(header, payload_digest, lease_nullifier, folded_receipt)
  end

  defp build_valid_affidavit_envelope(1) do
    ontology_hash = :binary.copy(<<0x81>>, 32)
    lease_nullifier = :binary.copy(<<0x82>>, 32)
    folded_receipt = :binary.copy(<<0x83>>, 32)

    # Data page at offset 128..192 (high-bit bytes so zero ASCII runs)
    {data_page, page_lo} =
      Enum.find_value(0x80..0xFF, fn byte ->
        dp = :binary.copy(<<byte>>, 64)
        <<lo::binary-size(16), _::binary-size(48)>> = :crypto.hash(:sha512, dp)
        if not has_ascii_run_4?(lo), do: {dp, lo}
      end)

    dir_entry = <<128::unsigned-64-little, 64::unsigned-64-little, page_lo::binary-size(16)>>
    dir_pad = <<0::256>>
    trailer_offset = 192

    {payload, payload_digest} =
      Enum.find_value(0..10_000, fn salt ->
        row_count = Bitwise.bor(0x8080_8080_8080_8000, salt)

        hdr =
          <<0x9F, 0x1A, 0xC4, 0x01, 0::unsigned-32-little, row_count::unsigned-64-little,
            1::unsigned-32-little, 0::unsigned-32-little, ontology_hash::binary-size(32),
            trailer_offset::unsigned-64-little>>

        payload = <<hdr::binary, dir_entry::binary, dir_pad::binary, data_page::binary>>
        pd = sha512_prefix32(payload)

        if not has_ascii_run_4?(payload) and not has_ascii_run_4?(pd) do
          {payload, pd}
        end
      end)

    build_shadow_and_concat(payload, payload_digest, lease_nullifier, folded_receipt)
  end

  defp build_ascii_tainted_affidavit_envelope do
    # Embed "TEST" inside ontology_hash while still sealing with legacy 0x9F1AC401 digest (SHA-512 leading 32 bytes)
    ontology_hash = <<"TEST", :binary.copy(<<0x81>>, 28)::binary>>
    lease_nullifier = :binary.copy(<<0x82>>, 32)
    folded_receipt = :binary.copy(<<0x83>>, 32)

    hdr =
      <<0x9F, 0x1A, 0xC4, 0x01, 0::unsigned-32-little, 0::unsigned-64-little,
        0::unsigned-32-little, 0::unsigned-32-little, ontology_hash::binary-size(32),
        64::unsigned-64-little>>

    pd = sha512_prefix32(hdr)
    epoch = 0x8080_8080_8080_8001

    seal_head =
      sha512_prefix32(
        "affidavit-core/aod/v1\0seal" <>
          pd <> <<epoch::unsigned-64-little>> <> lease_nullifier <> folded_receipt
      )

    pqc_seal = <<seal_head::binary-size(32), 0::size(216 * 8)>>

    <<hdr::binary, pd::binary, epoch::unsigned-64-little, lease_nullifier::binary,
      folded_receipt::binary, pqc_seal::binary>>
  end

  defp build_shadow_and_concat(payload, payload_digest, lease_nullifier, folded_receipt) do
    Enum.find_value(0..10_000, fn salt ->
      epoch = Bitwise.bor(0x8080_8080_8080_8000, salt)

      seal_head =
        sha512_prefix32(
          "affidavit-core/aod/v1\0seal" <>
            payload_digest <>
            <<epoch::unsigned-64-little>> <> lease_nullifier <> folded_receipt
        )

      if not has_ascii_run_4?(seal_head) do
        pqc_seal = <<seal_head::binary-size(32), 0::size(216 * 8)>>

        shadow =
          <<payload_digest::binary-size(32), epoch::unsigned-64-little,
            lease_nullifier::binary-size(32), folded_receipt::binary-size(32),
            pqc_seal::binary-size(248)>>

        <<payload::binary, shadow::binary>>
      end
    end)
  end

  defp build_non_zero_reserved_affidavit_envelope do
    ontology_hash = :binary.copy(<<0x81>>, 32)
    lease_nullifier = :binary.copy(<<0x82>>, 32)
    folded_receipt = :binary.copy(<<0x83>>, 32)

    {header, payload_digest} =
      Enum.find_value(0..10_000, fn salt ->
        row_count = Bitwise.bor(0x8080_8080_8080_8000, salt)

        hdr =
          <<0x9F, 0x1A, 0xC4, 0x01, 0::unsigned-32-little, row_count::unsigned-64-little,
            0::unsigned-32-little, 1::unsigned-32-little, ontology_hash::binary-size(32),
            64::unsigned-64-little>>

        pd = sha512_prefix32(hdr)

        if not has_ascii_run_4?(hdr) and not has_ascii_run_4?(pd) do
          {hdr, pd}
        end
      end)

    build_shadow_and_concat(header, payload_digest, lease_nullifier, folded_receipt)
  end

  defp has_ascii_run_4?(bin), do: scan_ascii(bin, 0)
  defp scan_ascii(_bin, 4), do: true
  defp scan_ascii(<<>>, _n), do: false

  defp scan_ascii(<<b, rest::binary>>, n) when b >= 0x20 and b <= 0x7E,
    do: scan_ascii(rest, n + 1)

  defp scan_ascii(<<_b, rest::binary>>, _n), do: scan_ascii(rest, 0)

  defp build_slack_zero_buffer_envelope do
    ontology_hash = :binary.copy(<<0x81>>, 32)
    lease_nullifier = :binary.copy(<<0x82>>, 32)
    folded_receipt = :binary.copy(<<0x83>>, 32)
    slack = :binary.copy(<<0x80>>, 64)

    {payload, payload_digest} =
      Enum.find_value(0..10_000, fn salt ->
        row_count = Bitwise.bor(0x8080_8080_8080_8000, salt)

        hdr =
          <<0x9F, 0x1A, 0xC4, 0x01, 0::unsigned-32-little, row_count::unsigned-64-little,
            0::unsigned-32-little, 0::unsigned-32-little, ontology_hash::binary-size(32),
            128::unsigned-64-little>>

        payload = <<hdr::binary, slack::binary>>
        pd = sha512_prefix32(payload)
        if not has_ascii_run_4?(payload) and not has_ascii_run_4?(pd), do: {payload, pd}
      end)

    build_shadow_and_concat(payload, payload_digest, lease_nullifier, folded_receipt)
  end

  defp put_byte_and_reseal(env, offset, byte_val) do
    replace_bytes_and_reseal(env, offset, <<byte_val>>)
  end

  defp replace_bytes_and_reseal(env, offset, bytes) do
    trailer_offset = byte_size(env) - 352
    payload = binary_part(env, 0, trailer_offset)
    prefix = binary_part(payload, 0, offset)
    suffix_start = offset + byte_size(bytes)
    suffix = binary_part(payload, suffix_start, trailer_offset - suffix_start)
    base_payload = <<prefix::binary, bytes::binary, suffix::binary>>

    {new_payload, pd} =
      Enum.find_value(0..10_000, fn salt ->
        <<hdr_pre::binary-size(8), _rc::binary-size(8), hdr_post::binary>> = base_payload
        row_count = Bitwise.bor(0x8080_8080_8080_8000, salt)
        cand = <<hdr_pre::binary, row_count::unsigned-64-little, hdr_post::binary>>
        pd = sha512_prefix32(cand)
        if not has_ascii_run_4?(cand) and not has_ascii_run_4?(pd), do: {cand, pd}
      end)

    lease_nullifier = :binary.copy(<<0x82>>, 32)
    folded_receipt = :binary.copy(<<0x83>>, 32)
    build_shadow_and_concat(new_payload, pd, lease_nullifier, folded_receipt)
  end

  defp sha512_prefix32(data) when is_binary(data) do
    <<prefix::binary-size(32), _rest::binary-size(32)>> = :crypto.hash(:sha512, data)
    prefix
  end
end
