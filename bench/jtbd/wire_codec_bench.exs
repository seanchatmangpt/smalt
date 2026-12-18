# Self-contained Elixir JTBD benchmark: Cryptographic Wire Framing × ClockPort × Clean-Room
# Run: elixir bench/jtbd/wire_codec_bench.exs

base_dir = Path.expand("../../adapters/exposure_lens/lib", __DIR__)

Code.compile_file(Path.join(base_dir, "exposure_lens.ex"))
Code.compile_file(Path.join(base_dir, "exposure_lens/wire_codec.ex"))
Code.compile_file(Path.join(base_dir, "exposure_lens/clock_port.ex"))
Code.compile_file(Path.join(base_dir, "exposure_lens/clean_room_ledger.ex"))

alias ExposureLens.{CleanRoomLedger, ClockPort, WireCodec}

defmodule JtbdBench do
  @moduledoc false

  def new_counter, do: :atomics.new(1, signed: false)
  def count(c), do: :atomics.get(c, 1)

  def assert_eq(counter, actual, expected, label) do
    :atomics.add(counter, 1, 1)

    if actual !== expected do
      raise "ASSERTION FAILED [#{label}]:\n  expected: #{inspect(expected)}\n  actual:   #{inspect(actual)}"
    end

    :ok
  end

  def assert_true(counter, cond_val, label) do
    :atomics.add(counter, 1, 1)

    if cond_val !== true do
      raise "ASSERTION FAILED [#{label}]: expected true, got #{inspect(cond_val)}"
    end

    :ok
  end

  def measure(name, iterations, warmup, fun) do
    for _ <- 1..warmup, do: fun.()

    t_start = :erlang.monotonic_time(:nanosecond)

    samples =
      for _ <- 1..iterations do
        t0 = :erlang.monotonic_time(:nanosecond)
        _ = fun.()
        t1 = :erlang.monotonic_time(:nanosecond)
        t1 - t0
      end

    t_end = :erlang.monotonic_time(:nanosecond)
    total_ns = max(t_end - t_start, 1)
    ops_sec = iterations * 1_000_000_000.0 / total_ns

    sorted = Enum.sort(samples)
    p50_us = percentile(sorted, iterations, 0.50) / 1_000.0
    p95_us = percentile(sorted, iterations, 0.95) / 1_000.0
    p99_us = percentile(sorted, iterations, 0.99) / 1_000.0

    %{
      name: name,
      iterations: iterations,
      ops_sec: ops_sec,
      p50_us: p50_us,
      p95_us: p95_us,
      p99_us: p99_us
    }
  end

  defp percentile(sorted, n, q) do
    idx = max(0, min(n - 1, trunc(Float.ceil(n * q)) - 1))
    Enum.at(sorted, idx)
  end

  def print_row(r) do
    IO.puts(
      String.pad_trailing(r.name, 42) <>
        String.pad_leading(format_ops(r.ops_sec), 14) <>
        String.pad_leading(:io_lib.format("~.2f", [r.p50_us]) |> IO.iodata_to_binary(), 10) <>
        String.pad_leading(:io_lib.format("~.2f", [r.p95_us]) |> IO.iodata_to_binary(), 10) <>
        String.pad_leading(:io_lib.format("~.2f", [r.p99_us]) |> IO.iodata_to_binary(), 10)
    )
  end

  defp format_ops(ops) when ops >= 1_000_000.0,
    do: (:io_lib.format("~.2fM", [ops / 1_000_000.0]) |> IO.iodata_to_binary())

  defp format_ops(ops) when ops >= 1_000.0,
    do: (:io_lib.format("~.2fk", [ops / 1_000.0]) |> IO.iodata_to_binary())

  defp format_ops(ops),
    do: (:io_lib.format("~.0f", [ops]) |> IO.iodata_to_binary())
end

c = JtbdBench.new_counter()

# Helpers
valid_sha512_uri = fn payload ->
  digest = :crypto.hash(:sha512, payload)
  b64 = Base.url_encode64(digest, padding: false)
  "ni:///sha-512;" <> b64
end

spec_doc = "RFC 8949 + ExposureLens Phase 0 public specification v26.12.18"
valid_ni = valid_sha512_uri.(spec_doc)

# ── 1. RFC 8949 §4.2.1 Canonical CBOR assertions ──────────────────────────────
# Bytewise lexicographic ordering: 1000 (0x19 0x03 0xE8) < "a" (0x61 0x61)
{:ok, ord_bytes} = WireCodec.encode_cbor(%{"a" => 1, 1000 => 2})
expected_ord = <<0xA2, 0x19, 0x03, 0xE8, 0x02, 0x61, 0x61, 0x01>>
JtbdBench.assert_eq(c, ord_bytes, expected_ord, "cbor_order_1000_lt_a")

# Duplicate encoded key refusal (string "a" and atom :a both encode to 0x61 0x61)
JtbdBench.assert_eq(
  c,
  WireCodec.encode_cbor(%{"a" => 1, :a => 2}),
  {:error, {0xE501, :duplicate_cbor_map_key}},
  "cbor_duplicate_key_refusal"
)

# Binary float refusal (0xE896)
JtbdBench.assert_eq(
  c,
  WireCodec.encode_cbor(1.5),
  {:error, {0xE896, :binary_float_forbidden}},
  "cbor_float_refusal_scalar"
)

JtbdBench.assert_eq(
  c,
  WireCodec.encode_cbor(%{"ratio" => 0.25}),
  {:error, {0xE896, :binary_float_forbidden}},
  "cbor_float_refusal_nested"
)

# 64-bit integer bounds
max_u64 = 0xFFFFFFFFFFFFFFFF
min_n64 = -0x10000000000000000

{:ok, enc_max_u64} = WireCodec.encode_cbor(max_u64)
JtbdBench.assert_eq(c, enc_max_u64, <<0x1B, max_u64::unsigned-big-64>>, "cbor_max_u64_ok")

JtbdBench.assert_eq(
  c,
  WireCodec.encode_cbor(max_u64 + 1),
  {:error, {0xE501, :cbor_integer_out_of_range}},
  "cbor_max_u64_overflow"
)

{:ok, enc_min_n64} = WireCodec.encode_cbor(min_n64)
JtbdBench.assert_eq(c, enc_min_n64, <<0x3B, max_u64::unsigned-big-64>>, "cbor_min_n64_ok")

JtbdBench.assert_eq(
  c,
  WireCodec.encode_cbor(min_n64 - 1),
  {:error, {0xE501, :cbor_integer_out_of_range}},
  "cbor_min_n64_underflow"
)

# Improper list refusal
JtbdBench.assert_eq(
  c,
  WireCodec.encode_cbor([1 | 2]),
  {:error, {0xE501, :unsupported_cbor_term}},
  "cbor_improper_list_refusal"
)

# Booleans, nil, proper list
{:ok, prim_bytes} = WireCodec.encode_cbor([true, false, nil, 0, -1])
JtbdBench.assert_eq(c, prim_bytes, <<0x85, 0xF5, 0xF4, 0xF6, 0x00, 0x20>>, "cbor_primitives")

# ── 2. 768B PccfV2 framing assertions ─────────────────────────────────────────
max_body = 692
payload_692 = :binary.copy(<<0xAB>>, max_body)
payload_693 = :binary.copy(<<0xAB>>, max_body + 1)

{:ok, frame_692} = WireCodec.encode_pccf_v2(payload_692)
JtbdBench.assert_eq(c, byte_size(frame_692), 768, "pccf_v2_frame_size_768")
JtbdBench.assert_eq(c, WireCodec.verify_pccf_v2(frame_692), {:ok, payload_692}, "pccf_v2_roundtrip_692")

# Exact boundary overflow
JtbdBench.assert_eq(
  c,
  WireCodec.encode_pccf_v2(payload_693),
  {:error, {0xE501, :pccf_payload_too_large}},
  "pccf_v2_overflow_693"
)

# Non-binary payload refusal
JtbdBench.assert_eq(
  c,
  WireCodec.encode_pccf_v2(:not_binary),
  {:error, {0xE501, :invalid_pccf_payload}},
  "pccf_v2_non_binary"
)

# Tampered payload byte -> 0xE503
<<prefix::binary-size(76), first_byte, rest::binary>> = frame_692
tampered_frame = <<prefix::binary, Bitwise.bxor(first_byte, 0x01), rest::binary>>
JtbdBench.assert_eq(
  c,
  WireCodec.verify_pccf_v2(tampered_frame),
  {:error, {0xE503, :pccf_digest_mismatch}},
  "pccf_v2_tamper_refusal"
)

# Truncated frame -> 0xE501
trunc_frame = binary_part(frame_692, 0, 767)
JtbdBench.assert_eq(
  c,
  WireCodec.verify_pccf_v2(trunc_frame),
  {:error, {0xE501, :invalid_pccf_frame}},
  "pccf_v2_trunc_frame_refusal"
)

# Truncated payload length header (still 768B) -> 0xE501
<<magic_and_digest::binary-size(72), _len::32, body::binary>> = frame_692
bad_len_frame = <<magic_and_digest::binary, 693::unsigned-big-32, body::binary>>
JtbdBench.assert_eq(
  c,
  WireCodec.verify_pccf_v2(bad_len_frame),
  {:error, {0xE501, :pccf_truncated_payload}},
  "pccf_v2_trunc_payload_len_refusal"
)

# Wrong magic -> 0xE501
bad_magic = <<"BADMAG\0\0", binary_part(frame_692, 8, 760)::binary>>
JtbdBench.assert_eq(
  c,
  WireCodec.verify_pccf_v2(bad_magic),
  {:error, {0xE501, :invalid_pccf_frame}},
  "pccf_v2_bad_magic_refusal"
)

# ── 3. 4,800B AOD2 footer + ni:///sha-512; + ClockPort assertions ─────────────
wal_bytes = "wal:epoch=42;payload=" <> ord_bytes
aod2_footer = WireCodec.encode_aod2_footer(wal_bytes, 42)
JtbdBench.assert_eq(c, byte_size(aod2_footer), 4_800, "aod2_size_4800")

<<aod_magic::binary-size(8), aod_epoch::unsigned-big-64, aod_digest::binary-size(64),
  aod_pad::binary-size(4_720)>> = aod2_footer

JtbdBench.assert_eq(c, aod_magic, "AOD2\0\0\0\0", "aod2_magic")
JtbdBench.assert_eq(c, aod_epoch, 42, "aod2_epoch")
JtbdBench.assert_eq(c, aod_digest, :crypto.hash(:sha512, wal_bytes), "aod2_sha512_digest")
JtbdBench.assert_eq(c, aod_pad, :binary.copy(<<0>>, 4_720), "aod2_zero_pad")

# ni:///sha-512; validation
JtbdBench.assert_eq(c, byte_size(valid_ni), 100, "ni_sha512_len_100")
JtbdBench.assert_eq(c, WireCodec.validate_ni_sha512(valid_ni), :ok, "ni_sha512_valid")

bad_chars_ni = "ni:///sha-512;" <> String.duplicate("!", 86)
JtbdBench.assert_eq(
  c,
  WireCodec.validate_ni_sha512(bad_chars_ni),
  {:error, {0xE882, :invalid_ni_sha512_chars}},
  "ni_sha512_bad_chars"
)

short_ni = "ni:///sha-512;" <> String.duplicate("A", 85)
JtbdBench.assert_eq(
  c,
  WireCodec.validate_ni_sha512(short_ni),
  {:error, {0xE882, :invalid_ni_sha512_length}},
  "ni_sha512_short"
)

JtbdBench.assert_eq(
  c,
  WireCodec.validate_ni_sha512(:bad),
  {:error, {0xE882, :invalid_ni_sha512_length}},
  "ni_sha512_non_binary"
)

# ClockPort UTC parsing + negative sub-day floor
{:ok, t0} = ClockPort.from_iso8601("2027-01-12T00:00:00Z")
{:ok, t_minus_1s} = ClockPort.from_iso8601("2027-01-11T23:59:59Z")
{:ok, t_minus_1d} = ClockPort.from_iso8601("2027-01-11T00:00:00Z")
{:ok, t_minus_1d_1s} = ClockPort.from_iso8601("2027-01-10T23:59:59Z")
{:ok, t_plus_1s} = ClockPort.from_iso8601("2027-01-12T00:00:01Z")

JtbdBench.assert_eq(c, ClockPort.days_between(t0, t_minus_1s), -1, "clock_neg_subday_minus_1s")
JtbdBench.assert_eq(c, ClockPort.days_between(t0, t_minus_1d), -1, "clock_neg_exact_1d")
JtbdBench.assert_eq(c, ClockPort.days_between(t0, t_minus_1d_1s), -2, "clock_neg_1d_1s_floor")
JtbdBench.assert_eq(c, ClockPort.days_between(t0, t_plus_1s), 0, "clock_pos_subday_floor_0")
JtbdBench.assert_eq(c, ClockPort.compare(t_minus_1s, t0), :lt, "clock_compare_lt")
JtbdBench.assert_eq(c, ClockPort.compare(t0, t0), :eq, "clock_compare_eq")
JtbdBench.assert_eq(c, ClockPort.compare(t_plus_1s, t0), :gt, "clock_compare_gt")

JtbdBench.assert_eq(
  c,
  ClockPort.from_iso8601("2027-01-12T00:00:00+02:00"),
  {:error, {0xE88B, :invalid_utc_timestamp}},
  "clock_reject_non_utc_offset"
)

JtbdBench.assert_eq(
  c,
  ClockPort.from_iso8601("not-a-timestamp"),
  {:error, {0xE88B, :invalid_utc_timestamp}},
  "clock_reject_malformed"
)

# ── 4. CleanRoomLedger.register_adapter/1 assertions ──────────────────────────
valid_adapter = %{
  adapter_id: "adapter-eu-data-act-01",
  clean_room_spec_digest: valid_ni,
  public_spec_url: "https://datatracker.ietf.org/doc/html/rfc8949"
}

{:ok, reg_ok} = CleanRoomLedger.register_adapter(valid_adapter)
JtbdBench.assert_eq(c, reg_ok.status, :CLEAN_ROOM_VERIFIED, "clean_room_valid_status")
JtbdBench.assert_eq(c, reg_ok.adapter_id, "adapter-eu-data-act-01", "clean_room_valid_id")

JtbdBench.assert_eq(
  c,
  CleanRoomLedger.register_adapter(Map.put(valid_adapter, :clean_room_spec_digest, "bad")),
  {:error, {0xEA0B, :missing_clean_room_spec_digest}},
  "clean_room_refuse_bad_digest"
)

JtbdBench.assert_eq(
  c,
  CleanRoomLedger.register_adapter(Map.put(valid_adapter, :publish_restricted_benchmark, true)),
  {:error, {0xEA0B, :restricted_benchmark_publication}},
  "clean_room_refuse_restricted_bench"
)

JtbdBench.assert_eq(
  c,
  CleanRoomLedger.register_adapter(Map.put(valid_adapter, :trademark_ui_clone, true)),
  {:error, {0xEA0B, :trademark_ui_clone_forbidden}},
  "clean_room_refuse_trademark_clone"
)

JtbdBench.assert_eq(
  c,
  CleanRoomLedger.register_adapter(Map.put(valid_adapter, :adapter_id, "   ")),
  {:error, {0xEA0B, :missing_adapter_id}},
  "clean_room_refuse_blank_id"
)

JtbdBench.assert_eq(
  c,
  CleanRoomLedger.register_adapter(nil),
  {:error, {0xEA0B, :invalid_adapter_record}},
  "clean_room_refuse_non_map"
)

# Check crypto posture / affidavit fail-closed sanity (lightweight cross-check)
JtbdBench.assert_eq(
  c,
  WireCodec.seal_via_affidavit(%{epoch: 1}, claimed_cmvp_validated: true),
  {:error, {0xEA16, :false_cmvp_claim_on_phase0}},
  "affidavit_false_cmvp_refusal"
)

JtbdBench.assert_eq(
  c,
  WireCodec.validate_crypto_posture(%{
    profiles: [ExposureLens.profile_cnsa2_oid(), ExposureLens.profile_eu_nato_oid()]
  }),
  {:error, {0xE824, :conflicting_crypto_profiles}},
  "crypto_posture_conflict_refusal"
)

# ── 5. Benchmarks ─────────────────────────────────────────────────────────────
canonical_payload_map = %{
  1000 => "int-key-first",
  "a" => "text-key-second",
  "epoch" => 42,
  "cutoff_utc" => ExposureLens.eu_data_act_cutoff_utc(),
  "spec_digest" => valid_ni,
  "flags" => [true, false, nil]
}

{:ok, sample_cbor} = WireCodec.encode_cbor(canonical_payload_map)
{:ok, sample_pccf} = WireCodec.encode_pccf_v2(sample_cbor)
JtbdBench.assert_true(c, byte_size(sample_cbor) <= max_body, "sample_cbor_fits_pccf_692")

n = 10_000
w = 1_000

results = [
  JtbdBench.measure("encode_cbor (canonical map, 1000 < \"a\")", n, w, fn ->
    {:ok, _} = WireCodec.encode_cbor(canonical_payload_map)
  end),
  JtbdBench.measure("encode_cbor (refuse duplicate key)", n, w, fn ->
    {:error, {0xE501, :duplicate_cbor_map_key}} = WireCodec.encode_cbor(%{"a" => 1, :a => 2})
  end),
  JtbdBench.measure("encode_cbor (refuse float 0xE896)", n, w, fn ->
    {:error, {0xE896, :binary_float_forbidden}} = WireCodec.encode_cbor(3.14)
  end),
  JtbdBench.measure("encode_pccf_v2 (exact 692B max_body)", n, w, fn ->
    {:ok, _} = WireCodec.encode_pccf_v2(payload_692)
  end),
  JtbdBench.measure("verify_pccf_v2 (valid 768B round-trip)", n, w, fn ->
    {:ok, _} = WireCodec.verify_pccf_v2(frame_692)
  end),
  JtbdBench.measure("verify_pccf_v2 (tamper refusal 0xE503)", n, w, fn ->
    {:error, {0xE503, :pccf_digest_mismatch}} = WireCodec.verify_pccf_v2(tampered_frame)
  end),
  JtbdBench.measure("encode_aod2_footer (4,800B SHA-512)", n, w, fn ->
    _ = WireCodec.encode_aod2_footer(wal_bytes, 42)
  end),
  JtbdBench.measure("validate_ni_sha512 (valid 100-char)", n, w, fn ->
    :ok = WireCodec.validate_ni_sha512(valid_ni)
  end),
  JtbdBench.measure("ClockPort.days_between (neg sub-day)", n, w, fn ->
    -1 = ClockPort.days_between(t0, t_minus_1s)
  end),
  JtbdBench.measure("CleanRoomLedger.register_adapter (ok)", n, w, fn ->
    {:ok, _} = CleanRoomLedger.register_adapter(valid_adapter)
  end),
  JtbdBench.measure("CleanRoomLedger.register_adapter (0xEA0B)", n, w, fn ->
    {:error, {0xEA0B, :restricted_benchmark_publication}} =
      CleanRoomLedger.register_adapter(Map.put(valid_adapter, :publish_restricted_benchmark, true))
  end),
  JtbdBench.measure("Cross-product E2E (Reg+CBOR+PCCF+AOD2+Clk)", div(n, 2), div(w, 2), fn ->
    {:ok, _reg} = CleanRoomLedger.register_adapter(valid_adapter)
    -1 = ClockPort.days_between(t0, t_minus_1s)
    {:ok, cbor} = WireCodec.encode_cbor(canonical_payload_map)
    {:ok, pccf} = WireCodec.encode_pccf_v2(cbor)
    {:ok, ^cbor} = WireCodec.verify_pccf_v2(pccf)
    _footer = WireCodec.encode_aod2_footer(pccf, 42)
  end)
]

IO.puts("=== JTBD-Armstrong-08: Wire Framing × ClockPort × Clean-Room Benchmark ===")
IO.puts("Elixir: #{System.version()} | OTP: #{:erlang.system_info(:otp_release)} | Assertions passed: #{JtbdBench.count(c)}")
IO.puts("Sample canonical CBOR bytes: #{byte_size(sample_cbor)} / 692 max_body | PccfV2: #{byte_size(sample_pccf)}B | AOD2: #{byte_size(aod2_footer)}B")
IO.puts("")
IO.puts(
  String.pad_trailing("Benchmark", 42) <>
    String.pad_leading("ops/sec", 14) <>
    String.pad_leading("p50 µs", 10) <>
    String.pad_leading("p95 µs", 10) <>
    String.pad_leading("p99 µs", 10)
)
IO.puts(String.duplicate("-", 86))
Enum.each(results, &JtbdBench.print_row/1)
IO.puts(String.duplicate("-", 86))
IO.puts("PASS (#{JtbdBench.count(c)} assertions, 0 failures)")
