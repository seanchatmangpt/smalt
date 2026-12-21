defmodule Smalt.Aoq.Wire261221Test do
  use ExUnit.Case, async: true

  alias Smalt.Aoq.Wire261221

  @golden_path Path.expand("../../data/aoq_26_12_21_golden.hex", __DIR__)

  test "decodes golden 26.12.21 hex byte-for-byte and roundtrips" do
    hex = File.read!(@golden_path)
    assert byte_size(hex) == 385

    {:ok, raw} = Base.decode16(String.trim(hex), case: :mixed)
    assert byte_size(raw) == 192

    assert {:ok, header} = Wire261221.decode_hex(hex)
    assert header.magic == <<"AOQ", 0>>
    assert header.version == <<0x26, 0x12, 0x21, 0x00>>
    assert header.sequence == 1
    assert header.timestamp == 42
    assert header.flags == 0x0014
    assert header.kind == 1
    assert header.payload_len == 64
    assert header.tag == "ABCD"
    assert {:ok, ^raw} = Wire261221.encode(header)
  end

  test "rejects 1-byte flip in magic/version and wrong length" do
    {:ok, raw} = @golden_path |> File.read!() |> String.trim() |> Base.decode16(case: :mixed)
    <<b0, rest::binary>> = raw
    flipped = <<Bitwise.bxor(b0, 1), rest::binary>>
    assert {:error, :invalid_magic} = Wire261221.decode(flipped)

    assert {:error, :invalid_length} = Wire261221.decode(binary_part(raw, 0, 191))
  end

  test "red witnesses: bad_profile, unknown_flags, payload_too_large, bad_gleif_elf on decode and encode" do
    {:ok, raw} = @golden_path |> File.read!() |> String.trim() |> Base.decode16(case: :mixed)
    {:ok, header} = Wire261221.decode(raw)

    assert {:error, :bad_profile} = Wire261221.encode(%{header | flags: 0x0099})
    assert {:error, :unknown_flags} = Wire261221.encode(%{header | kind: 0x0010})
    assert {:error, :payload_too_large} = Wire261221.encode(%{header | payload_len: 65_537})
    assert {:error, :bad_gleif_elf} = Wire261221.encode(%{header | tag: "ab_1"})

    put_bytes = fn bin, offset, replacement ->
      size = byte_size(replacement)
      <<prefix::binary-size(offset), _::binary-size(size), suffix::binary>> = bin
      <<prefix::binary, replacement::binary, suffix::binary>>
    end

    assert {:error, :bad_profile} = Wire261221.decode(put_bytes.(raw, 24, <<0x00, 0x99>>))
    assert {:error, :unknown_flags} = Wire261221.decode(put_bytes.(raw, 26, <<0xFF, 0x00>>))

    assert {:error, :payload_too_large} =
             Wire261221.decode(put_bytes.(raw, 28, <<65_537::big-unsigned-integer-size(32)>>))

    assert {:error, :bad_gleif_elf} = Wire261221.decode(put_bytes.(raw, 32, "ab_1"))
  end

  test "emits 0xE607 refusal on PccfV2 768 B mismatch" do
    assert :ok = Wire261221.check_pccf_v2(:binary.copy(<<0>>, 768))

    assert {:error, {:refusal, 0xE607, :pccf_v2_length_mismatch}} =
             Wire261221.check_pccf_v2(:binary.copy(<<0>>, 767))
  end
end
