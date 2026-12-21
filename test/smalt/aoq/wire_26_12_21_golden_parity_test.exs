defmodule Smalt.Aoq.Wire261221GoldenParityTest do
  use ExUnit.Case, async: true

  alias Smalt.Aoq.Wire261221

  @golden_path Path.expand("../../data/aoq_26_12_21_golden.hex", __DIR__)
  @prefix_bytes 192
  @profile_cnsa2_nss 0x0014
  @profile_eu_nato_hybrid 0x0015
  @pccf_v2_bytes 768
  @refusal_pccf_v2_mismatch 0xE607
  @ws4_frame_count 256
  @ws4_max_payload 65_536

  defp golden_raw do
    @golden_path |> File.read!() |> String.trim() |> Base.decode16!(case: :mixed)
  end

  defp put_bytes(bin, offset, replacement) do
    size = byte_size(replacement)
    <<prefix::binary-size(offset), _::binary-size(size), suffix::binary>> = bin
    <<prefix::binary, replacement::binary, suffix::binary>>
  end

  test "192 B prefix layout sums to exact field widths and matches golden hex" do
    raw = golden_raw()
    assert Wire261221.header_bytes() == @prefix_bytes
    assert byte_size(raw) == @prefix_bytes

    assert {:ok, header} = Wire261221.decode(raw)

    assert byte_size(header.magic) == 4
    assert byte_size(header.version) == 4
    assert byte_size(header.tag) == 4
    assert byte_size(header.nonce) == 12
    assert byte_size(header.session_id) == 16
    assert byte_size(header.sig_block) == 64
    assert byte_size(header.digest_a) == 32
    assert byte_size(header.digest_b) == 32

    field_sum = 4 + 4 + 8 + 8 + 2 + 2 + 4 + 4 + 12 + 16 + 64 + 32 + 32
    assert field_sum == @prefix_bytes

    assert binary_part(raw, 0, 4) == header.magic
    assert binary_part(raw, 4, 4) == header.version
    assert binary_part(raw, 24, 2) == <<header.flags::big-unsigned-integer-size(16)>>
    assert binary_part(raw, 26, 2) == <<header.kind::big-unsigned-integer-size(16)>>
    assert binary_part(raw, 28, 4) == <<header.payload_len::big-unsigned-integer-size(32)>>
    assert binary_part(raw, 32, 4) == header.tag
    assert binary_part(raw, 36, 12) == header.nonce
    assert binary_part(raw, 48, 16) == header.session_id
    assert binary_part(raw, 64, 64) == header.sig_block
    assert binary_part(raw, 128, 32) == header.digest_a
    assert binary_part(raw, 160, 32) == header.digest_b

    assert {:ok, ^raw} = Wire261221.encode(header)
  end

  test "0x0014 and 0x0015 profiles are distinct and unlisted profiles fail closed" do
    raw = golden_raw()
    {:ok, h14} = Wire261221.decode(put_bytes(raw, 24, <<@profile_cnsa2_nss::big-unsigned-16>>))
    {:ok, h15} = Wire261221.decode(put_bytes(raw, 24, <<@profile_eu_nato_hybrid::big-unsigned-16>>))

    assert h14.flags == @profile_cnsa2_nss
    assert h15.flags == @profile_eu_nato_hybrid
    refute h14.flags == h15.flags

    {:ok, enc14} = Wire261221.encode(h14)
    {:ok, enc15} = Wire261221.encode(h15)
    assert binary_part(enc14, 24, 2) == <<0x00, 0x14>>
    assert binary_part(enc15, 24, 2) == <<0x00, 0x15>>
    refute enc14 == enc15

    for bad <- [0x0000, 0x0013, 0x0016, 0xFFFF] do
      assert {:error, :bad_profile} =
               Wire261221.decode(put_bytes(raw, 24, <<bad::big-unsigned-16>>))

      assert {:error, :bad_profile} = Wire261221.encode(%{h14 | flags: bad})
    end
  end

  test "768 B PccfV2 conservation enforces exact size and emits 0xE607 refusal" do
    assert Wire261221.pccf_v2_bytes() == @pccf_v2_bytes
    assert Wire261221.refusal_code_pccf_v2_mismatch() == @refusal_pccf_v2_mismatch
    assert :ok = Wire261221.check_pccf_v2(:binary.copy(<<0>>, @pccf_v2_bytes))

    for bad_len <- [0, 767, 769] do
      assert {:error, {:refusal, @refusal_pccf_v2_mismatch, :pccf_v2_length_mismatch}} =
               Wire261221.check_pccf_v2(:binary.copy(<<0>>, bad_len))
    end
  end

  test "W-S4 256 * 65_536 payload math matches frame boundary" do
    raw = golden_raw()
    assert @ws4_frame_count * @ws4_max_payload == 16_777_216
    assert @ws4_frame_count * (@prefix_bytes + @ws4_max_payload) == 16_826_368

    at_max = put_bytes(raw, 28, <<@ws4_max_payload::big-unsigned-integer-size(32)>>)
    assert {:ok, header} = Wire261221.decode(at_max)
    assert header.payload_len == @ws4_max_payload
    assert {:ok, ^at_max} = Wire261221.encode(header)

    over_max = put_bytes(raw, 28, <<@ws4_max_payload + 1::big-unsigned-integer-size(32)>>)
    assert {:error, :payload_too_large} = Wire261221.decode(over_max)
    assert {:error, :payload_too_large} = Wire261221.encode(%{header | payload_len: @ws4_max_payload + 1})
  end
end
