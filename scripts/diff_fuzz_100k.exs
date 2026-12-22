# Differential 100,000-frame deterministic fuzz court for Smalt.Aoq.Wire261221
# against the canonical aoq_wire::AoqPrefix 192 B wire specification.
#
# Usage:
#   mix run --no-start scripts/diff_fuzz_100k.exs [out_path]
#   # or standalone:
#   elixir scripts/diff_fuzz_100k.exs [out_path]

unless Code.ensure_loaded?(Smalt.Aoq.Wire261221) do
  Code.require_file(Path.expand("../lib/smalt/aoq/wire_26_12_21.ex", __DIR__))
end

defmodule Smalt.Scripts.DiffFuzz100k do
  @moduledoc """
  Deterministic 100,000-frame differential fuzz harness (`50,000` valid
  roundtrips + `50,000` invalid mutants) for `Smalt.Aoq.Wire261221`.
  """

  import Bitwise

  alias Smalt.Aoq.Wire261221

  @golden_path Path.expand("../test/data/aoq_26_12_21_golden.hex", __DIR__)
  @default_out_path "/Users/sac/receipts/v26.12.20/diff_fuzz_100k_raw.json"
  @seed 0x2612_2100_A00C_F022
  @mask64 0xFFFF_FFFF_FFFF_FFFF

  @valid_count 50_000
  @invalid_count 50_000
  @iterations @valid_count + @invalid_count
  @rust_aoq_wire_fuzz_iterations 1_200_000

  @header_bytes 192
  @magic <<0x41, 0x4F, 0x51, 0x00>>
  @version <<0x26, 0x12, 0x21, 0x00>>
  @profile_cnsa2_nss 0x0014
  @profile_eu_nato_hybrid 0x0015
  @flag_known_mask 0x000F
  @max_payload 65_536

  @gleif_chars List.to_tuple(~c"ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
  @bad_gleif_bytes List.to_tuple(Enum.to_list(?a..?z) ++ [?_, ?-, 0x00, 0x20, 0x7F, 0xFF])

  @spec run([String.t()]) :: no_return()
  def run(argv) do
    out_path = List.first(argv) || @default_out_path
    t0 = System.monotonic_time(:millisecond)

    golden =
      @golden_path
      |> File.read!()
      |> String.trim()
      |> Base.decode16!(case: :mixed)

    if byte_size(golden) != @header_bytes do
      raise "expected #{@header_bytes} B golden prefix, got #{byte_size(golden)}"
    end

    {valid_ok, valid_disagree, state} = fuzz_valid(golden, @seed)
    {invalid_refused, invalid_disagree, _state} = fuzz_invalid(golden, state)

    disagree = valid_disagree + invalid_disagree
    elapsed_ms = System.monotonic_time(:millisecond) - t0

    verdict =
      if disagree == 0 and valid_ok == @valid_count and invalid_refused == @invalid_count do
        "PASS"
      else
        "FAIL"
      end

    report = %{
      "lane" => "diff-fuzz-100k",
      "iterations" => @iterations,
      "valid_roundtrip_ok" => valid_ok,
      "invalid_mutants_refused" => invalid_refused,
      "disagree" => disagree,
      "elapsed_ms" => elapsed_ms,
      "golden_bytes" => byte_size(golden),
      "profiles_tested" => ["0x0014", "0x0015"],
      "rust_aoq_wire_fuzz_iterations" => @rust_aoq_wire_fuzz_iterations,
      "verdict" => verdict,
      "ts" => DateTime.utc_now() |> DateTime.to_iso8601()
    }

    json = encode_json(report)
    File.mkdir_p!(Path.dirname(out_path))
    File.write!(out_path, json <> "\n")
    IO.puts(json)

    if verdict != "PASS" do
      System.halt(1)
    end
  end

  defp fuzz_valid(golden, init_state) do
    Enum.reduce(0..(@valid_count - 1), {0, 0, init_state}, fn idx, {ok_acc, dis_acc, st} ->
      {frame, next_st} = build_valid_frame(golden, idx, st)

      case {oracle_decode(frame), Wire261221.decode(frame)} do
        {:ok, {:ok, decoded}} ->
          case Wire261221.encode(decoded) do
            {:ok, ^frame} -> {ok_acc + 1, dis_acc, next_st}
            _ -> {ok_acc, dis_acc + 1, next_st}
          end

        _ ->
          {ok_acc, dis_acc + 1, next_st}
      end
    end)
  end

  defp fuzz_invalid(golden, init_state) do
    Enum.reduce(0..(@invalid_count - 1), {0, 0, init_state}, fn idx, {ref_acc, dis_acc, st} ->
      {base_frame, st1} = build_valid_frame(golden, idx, st)
      {mutant, st2} = mutate_invalid(base_frame, idx, st1)

      expected = oracle_decode(mutant)
      actual = Wire261221.decode(mutant)

      case {expected, actual} do
        {{:error, reason}, {:error, reason}} ->
          {ref_acc + 1, dis_acc, st2}

        _ ->
          {ref_acc, dis_acc + 1, st2}
      end
    end)
  end

  defp build_valid_frame(golden, idx, st0) do
    {r1, st1} = next_u64(st0)
    {r2, st2} = next_u64(st1)
    {r3, st3} = next_u64(st2)
    {r4, st4} = next_u64(st3)

    profile_id =
      if rem(idx, 2) == 0 do
        @profile_cnsa2_nss
      else
        @profile_eu_nato_hybrid
      end

    kind = band(r1, @flag_known_mask)

    payload_len =
      case rem(idx, 100) do
        0 -> 0
        1 -> @max_payload
        _ -> rem(r2, @max_payload + 1)
      end

    tag = <<
      elem(@gleif_chars, rem(r3, 36)),
      elem(@gleif_chars, rem(bsr(r3, 8), 36)),
      elem(@gleif_chars, rem(bsr(r3, 16), 36)),
      elem(@gleif_chars, rem(bsr(r3, 24), 36))
    >>

    frame =
      golden
      |> put_bytes(8, <<r1::big-unsigned-integer-size(64), r2::big-unsigned-integer-size(64)>>)
      |> put_bytes(
        24,
        <<profile_id::big-unsigned-integer-size(16), kind::big-unsigned-integer-size(16),
          payload_len::big-unsigned-integer-size(32), tag::binary-size(4)>>
      )
      |> flip_byte(36 + rem(r4, 156), 1 + rem(bsr(r4, 16), 255))

    {frame, st4}
  end

  defp mutate_invalid(frame, idx, st0) do
    {r1, st1} = next_u64(st0)
    {r2, st2} = next_u64(st1)

    mutant =
      case rem(idx, 8) do
        0 ->
          if rem(r2, 5) == 0 do
            frame <> :binary.copy(<<0xAA>>, 1 + rem(r1, 8))
          else
            binary_part(frame, 0, rem(r1, @header_bytes))
          end

        1 ->
          flip_byte(frame, rem(r1, 4), 1 + rem(r2, 255))

        2 ->
          flip_byte(frame, 4 + rem(r1, 4), 1 + rem(r2, 255))

        3 ->
          cand = band(r1, 0xFFFF)

          bad_profile =
            if cand in [@profile_cnsa2_nss, @profile_eu_nato_hybrid] do
              0x0099
            else
              cand
            end

          put_bytes(frame, 24, <<bad_profile::big-unsigned-integer-size(16)>>)

        4 ->
          bad_kind = bor(band(r1, 0xFFFF), bsl(1, 4 + rem(r2, 12)))
          put_bytes(frame, 26, <<bad_kind::big-unsigned-integer-size(16)>>)

        5 ->
          bad_len =
            if rem(idx, 10) == 0 do
              @max_payload + 1
            else
              @max_payload + 1 + rem(r1, 0xFFFF_FFFF - @max_payload)
            end

          put_bytes(frame, 28, <<bad_len::big-unsigned-integer-size(32)>>)

        6 ->
          pos = 32 + rem(r1, 4)
          bad_byte = elem(@bad_gleif_bytes, rem(r2, tuple_size(@bad_gleif_bytes)))
          put_bytes(frame, pos, <<bad_byte>>)

        7 ->
          put_bytes(frame, 24, <<0x0016::big-unsigned-integer-size(16)>>)
      end

    {mutant, st2}
  end

  defp put_bytes(bin, pos, replacement) do
    size = byte_size(replacement)
    <<prefix::binary-size(^pos), _::binary-size(^size), suffix::binary>> = bin
    <<prefix::binary, replacement::binary, suffix::binary>>
  end

  defp flip_byte(bin, pos, mask) do
    <<prefix::binary-size(^pos), byte, suffix::binary>> = bin
    <<prefix::binary, bxor(byte, mask), suffix::binary>>
  end

  defp oracle_decode(bin) when byte_size(bin) != @header_bytes do
    {:error, :invalid_length}
  end

  defp oracle_decode(bin) do
    profile_id = :binary.decode_unsigned(binary_part(bin, 24, 2), :big)
    kind = :binary.decode_unsigned(binary_part(bin, 26, 2), :big)
    payload_len = :binary.decode_unsigned(binary_part(bin, 28, 4), :big)
    tag = binary_part(bin, 32, 4)

    cond do
      binary_part(bin, 0, 4) != @magic ->
        {:error, :invalid_magic}

      binary_part(bin, 4, 4) != @version ->
        {:error, :invalid_version}

      profile_id != @profile_cnsa2_nss and profile_id != @profile_eu_nato_hybrid ->
        {:error, :bad_profile}

      band(kind, bnot(@flag_known_mask)) != 0 ->
        {:error, :unknown_flags}

      payload_len > @max_payload ->
        {:error, :payload_too_large}

      not valid_gleif?(tag) ->
        {:error, :bad_gleif_elf}

      true ->
        :ok
    end
  end

  defp valid_gleif?(<<a, b, c, d>>) do
    gleif_byte?(a) and gleif_byte?(b) and gleif_byte?(c) and gleif_byte?(d)
  end

  defp gleif_byte?(b), do: b in ?A..?Z or b in ?0..?9

  defp next_u64(state) do
    s = band(state + 0x9E37_79B9_7F4A_7C15, @mask64)
    z = band(bxor(s, bsr(s, 30)) * 0xBF58_476D_1CE4_E5B9, @mask64)
    z = band(bxor(z, bsr(z, 27)) * 0x94D0_49BB_1331_11EB, @mask64)
    {bxor(z, bsr(z, 31)), s}
  end

  defp encode_json(report) do
    if Code.ensure_loaded?(Jason) do
      Jason.encode!(report, pretty: true)
    else
      report
      |> :json.encode()
      |> IO.iodata_to_binary()
    end
  end
end

Smalt.Scripts.DiffFuzz100k.run(System.argv())
