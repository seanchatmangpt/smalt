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
    assert Wire261221.encode(header) == raw
  end

  test "rejects 1-byte flip in magic/version and wrong length" do
    {:ok, raw} = @golden_path |> File.read!() |> String.trim() |> Base.decode16(case: :mixed)
    <<b0, rest::binary>> = raw
    flipped = <<Bitwise.bxor(b0, 1), rest::binary>>
    assert {:error, :invalid_magic} = Wire261221.decode(flipped)

    assert {:error, :invalid_length} = Wire261221.decode(binary_part(raw, 0, 191))
  end

  test "emits 0xE606 refusal on PccfV2 768 B mismatch" do
    assert :ok = Wire261221.check_pccf_v2(:binary.copy(<<0>>, 768))

    assert {:error, {:refusal, 0xE606, :pccf_v2_length_mismatch}} =
             Wire261221.check_pccf_v2(:binary.copy(<<0>>, 767))
  end
end
