defmodule Smalt.ArrowBlackboardTest do
  use ExUnit.Case, async: true

  alias Smalt.ArrowBlackboard

  @refusal_code 0xEB10
  @zero_reserved <<0::256>>

  @valid_min_hex "414f534c01000000000000000000000001000000000000004000000000000000" <>
                   "0000000000000000000000000000000000000000000000000000000000000000"

  @valid_4k_hex "414f534c01000000c00000000000000000100000000000004000000000000000" <>
                  "0000000000000000000000000000000000000000000000000000000000000000"

  @negative_vectors [
    %{
      id: :bad_magic,
      magic: "XXXX",
      flags: 1,
      offset_bytes: 192,
      payload_len: 4096,
      alignment_bytes: 64,
      reserved: <<0::256>>,
      slab_check?: false,
      header_hex:
        "5858585801000000c00000000000000000100000000000004000000000000000" <>
          "0000000000000000000000000000000000000000000000000000000000000000"
    },
    %{
      id: :flags_zero,
      magic: "AOSL",
      flags: 0,
      offset_bytes: 192,
      payload_len: 4096,
      alignment_bytes: 64,
      reserved: <<0::256>>,
      slab_check?: true,
      header_hex:
        "414f534c00000000c00000000000000000100000000000004000000000000000" <>
          "0000000000000000000000000000000000000000000000000000000000000000"
    },
    %{
      id: :flags_extra_bit,
      magic: "AOSL",
      flags: 3,
      offset_bytes: 192,
      payload_len: 4096,
      alignment_bytes: 64,
      reserved: <<0::256>>,
      slab_check?: true,
      header_hex:
        "414f534c03000000c00000000000000000100000000000004000000000000000" <>
          "0000000000000000000000000000000000000000000000000000000000000000"
    },
    %{
      id: :unaligned_offset,
      magic: "AOSL",
      flags: 1,
      offset_bytes: 32,
      payload_len: 4096,
      alignment_bytes: 64,
      reserved: <<0::256>>,
      slab_check?: true,
      header_hex:
        "414f534c01000000200000000000000000100000000000004000000000000000" <>
          "0000000000000000000000000000000000000000000000000000000000000000"
    },
    %{
      id: :bad_alignment,
      magic: "AOSL",
      flags: 1,
      offset_bytes: 192,
      payload_len: 4096,
      alignment_bytes: 32,
      reserved: <<0::256>>,
      slab_check?: true,
      header_hex:
        "414f534c01000000c00000000000000000100000000000002000000000000000" <>
          "0000000000000000000000000000000000000000000000000000000000000000"
    },
    %{
      id: :zero_payload,
      magic: "AOSL",
      flags: 1,
      offset_bytes: 192,
      payload_len: 0,
      alignment_bytes: 64,
      reserved: <<0::256>>,
      slab_check?: true,
      header_hex:
        "414f534c01000000c00000000000000000000000000000004000000000000000" <>
          "0000000000000000000000000000000000000000000000000000000000000000"
    },
    %{
      id: :offset_len_overflow,
      magic: "AOSL",
      flags: 1,
      offset_bytes: 18_446_744_073_709_551_552,
      payload_len: 64,
      alignment_bytes: 64,
      reserved: <<0::256>>,
      slab_check?: true,
      header_hex:
        "414f534c01000000c0ffffffffffffff40000000000000004000000000000000" <>
          "0000000000000000000000000000000000000000000000000000000000000000"
    },
    %{
      id: :nonzero_reserved,
      magic: "AOSL",
      flags: 1,
      offset_bytes: 192,
      payload_len: 4096,
      alignment_bytes: 64,
      reserved: <<0::248, 1>>,
      slab_check?: false,
      header_hex:
        "414f534c01000000c00000000000000000100000000000004000000000000000" <>
          "0000000000000000000000000000000000000000000000000000000000000001"
    }
  ]

  describe "AOSL constants, companion frame sizes, and posture" do
    test "exposes exact 64-byte LE header constants and 0xEB10 refusal code" do
      assert ArrowBlackboard.magic() == "AOSL"
      assert ArrowBlackboard.magic() == <<0x41, 0x4F, 0x53, 0x4C>>
      assert ArrowBlackboard.header_bytes() == 64
      assert ArrowBlackboard.alignment_bytes() == 64
      assert ArrowBlackboard.flag_arrow_slab() == 1
      assert ArrowBlackboard.refusal_code() == 0xEB10
      assert ArrowBlackboard.refusal_code() == 60_176
    end

    test "reports companion 64-byte-aligned frame sizes and PARTIAL_ALIVE posture" do
      assert ArrowBlackboard.aoq1_v4_header_bytes() == 192
      assert rem(ArrowBlackboard.aoq1_v4_header_bytes(), 64) == 0

      assert ArrowBlackboard.pccf_v2_bytes() == 768
      assert rem(ArrowBlackboard.pccf_v2_bytes(), 64) == 0

      assert ArrowBlackboard.aod2_footer_bytes() == 4800
      assert rem(ArrowBlackboard.aod2_footer_bytes(), 64) == 0

      assert ArrowBlackboard.companion_frame_sizes() == %{
               aoq1_v4_header: 192,
               pccf_v2: 768,
               aod2_footer: 4800
             }

      assert ArrowBlackboard.tls_profile() == "0.20.3"
      assert ArrowBlackboard.ga_eligible?() == false
      assert ArrowBlackboard.standing() == :PARTIAL_ALIVE

      assert ArrowBlackboard.boundary_contract() == %{
               tls_profile: "0.20.3",
               header_bytes: 64,
               alignment_bytes: 64,
               flag_arrow_slab: 1,
               refusal_code: 0xEB10,
               companion_frame_sizes: %{
                 aoq1_v4_header: 192,
                 pccf_v2: 768,
                 aod2_footer: 4800
               },
               wasm_strip_posture: :density_only,
               ga_eligible: false,
               standing: :PARTIAL_ALIVE
             }
    end
  end

  describe "valid_min, valid_4k, and round-trip encode/decode" do
    test "valid_min (offset=0, payload_len=1) matches pinned wire vector and round-trips" do
      expected_wire = Base.decode16!(@valid_min_hex, case: :lower)
      assert byte_size(expected_wire) == 64

      assert {:ok, hdr} = ArrowBlackboard.new(0, 1)

      assert hdr == %ArrowBlackboard{
               magic: "AOSL",
               flags: 1,
               offset_bytes: 0,
               payload_len: 1,
               alignment_bytes: 64,
               reserved: @zero_reserved
             }

      assert :ok == ArrowBlackboard.validate(hdr)
      assert :ok == ArrowBlackboard.validate_slab(64, 0, 1, 1)

      assert {:ok, wire} = ArrowBlackboard.encode(hdr)
      assert wire == expected_wire
      assert {:ok, ^expected_wire} = ArrowBlackboard.to_le_bytes(hdr)

      assert {:ok, ^hdr} = ArrowBlackboard.decode(wire)
      assert {:ok, ^hdr} = ArrowBlackboard.from_le_bytes(wire)
    end

    test "valid_4k (offset=192, payload_len=4096) matches pinned wire vector and LE layout" do
      expected_wire = Base.decode16!(@valid_4k_hex, case: :lower)
      assert byte_size(expected_wire) == 64

      assert {:ok, hdr} = ArrowBlackboard.new(192, 4096)
      assert :ok == ArrowBlackboard.validate(hdr)
      assert :ok == ArrowBlackboard.validate_slab(64, 192, 1, 4096)

      assert {:ok, wire} = ArrowBlackboard.encode(hdr)
      assert wire == expected_wire
      assert {:ok, ^expected_wire} = ArrowBlackboard.to_le_bytes(hdr)

      assert <<"AOSL", 1::little-unsigned-32, 192::little-unsigned-64, 4096::little-unsigned-64,
               64::little-unsigned-64, @zero_reserved::binary>> = wire

      assert {:ok, ^hdr} = ArrowBlackboard.decode(wire)
      assert {:ok, ^hdr} = ArrowBlackboard.from_le_bytes(wire)
    end

    test "round-trips companion frame payload lengths and exact u64_max extent boundary" do
      cases = [
        {64, ArrowBlackboard.aoq1_v4_header_bytes()},
        {256, ArrowBlackboard.pccf_v2_bytes()},
        {1024, ArrowBlackboard.aod2_footer_bytes()},
        {64, 0xFFFF_FFFF_FFFF_FFFF - 64},
        {0xFFFF_FFFF_FFFF_FFC0, 63}
      ]

      for {offset_bytes, payload_len} <- cases do
        assert {:ok, hdr} = ArrowBlackboard.new(offset_bytes, payload_len)
        assert {:ok, wire} = ArrowBlackboard.encode(hdr)
        assert byte_size(wire) == 64
        assert {:ok, ^hdr} = ArrowBlackboard.decode(wire)
      end
    end
  end

  describe "all 8 0xEB10 negative cases" do
    test "refuses every pinned 0xEB10 vector on decode, from_le_bytes, validate, encode, new, and validate_slab" do
      assert length(@negative_vectors) == 8

      for vec <- @negative_vectors do
        wire = Base.decode16!(vec.header_hex, case: :lower)
        assert byte_size(wire) == 64, "vector #{vec.id} wire length must be 64"

        assert {:error, @refusal_code} == ArrowBlackboard.decode(wire),
               "expected 0xEB10 from decode/1 for #{vec.id}"

        assert {:error, @refusal_code} == ArrowBlackboard.from_le_bytes(wire),
               "expected 0xEB10 from from_le_bytes/1 for #{vec.id}"

        bad_struct = %ArrowBlackboard{
          magic: vec.magic,
          flags: vec.flags,
          offset_bytes: vec.offset_bytes,
          payload_len: vec.payload_len,
          alignment_bytes: vec.alignment_bytes,
          reserved: vec.reserved
        }

        assert {:error, @refusal_code} == ArrowBlackboard.validate(bad_struct),
               "expected 0xEB10 from validate/1 for #{vec.id}"

        assert {:error, @refusal_code} == ArrowBlackboard.encode(bad_struct),
               "expected 0xEB10 from encode/1 for #{vec.id}"

        assert {:error, @refusal_code} == ArrowBlackboard.to_le_bytes(bad_struct),
               "expected 0xEB10 from to_le_bytes/1 for #{vec.id}"

        assert {:error, @refusal_code} ==
                 ArrowBlackboard.new(vec.offset_bytes, vec.payload_len,
                   magic: vec.magic,
                   flags: vec.flags,
                   alignment_bytes: vec.alignment_bytes,
                   reserved: vec.reserved
                 ),
               "expected 0xEB10 from new/3 for #{vec.id}"

        if vec.slab_check? do
          assert {:error, @refusal_code} ==
                   ArrowBlackboard.validate_slab(
                     vec.alignment_bytes,
                     vec.offset_bytes,
                     vec.flags,
                     vec.payload_len
                   ),
                 "expected 0xEB10 from validate_slab/4 for #{vec.id}"
        end
      end
    end

    test "refuses additional boundary mutations per 0xEB10 failure class with 60176" do
      {:ok, valid} = ArrowBlackboard.new(192, 4096)

      mutations = [
        %{valid | magic: "NOPE"},
        %{valid | magic: "aosl"},
        %{valid | magic: <<0, 0, 0, 0>>},
        %{valid | flags: 2},
        %{valid | flags: 0x81},
        %{valid | flags: 0xFFFF_FFFF},
        %{valid | offset_bytes: 1},
        %{valid | offset_bytes: 65},
        %{valid | offset_bytes: -64},
        %{valid | alignment_bytes: 0},
        %{valid | alignment_bytes: 128},
        %{valid | alignment_bytes: -64},
        %{valid | payload_len: -1},
        %{valid | offset_bytes: 0, payload_len: 0x1_0000_0000_0000_0000},
        %{valid | reserved: <<1, 0::248>>}
      ]

      for bad <- mutations do
        assert {:error, 60_176} == ArrowBlackboard.validate(bad)
        assert {:error, 60_176} == ArrowBlackboard.encode(bad)
      end
    end
  end

  describe "framing lengths, malformed inputs, and 0.20.3 boundary admission" do
    test "refuses non-64-byte binaries and non-binary terms with 0xEB10" do
      valid_wire = Base.decode16!(@valid_min_hex, case: :lower)

      for bad_input <- [
            <<>>,
            "AOSL",
            binary_part(valid_wire, 0, 63),
            valid_wire <> <<0>>,
            nil,
            123,
            :invalid,
            %{}
          ] do
        assert {:error, @refusal_code} == ArrowBlackboard.decode(bad_input)
        assert {:error, @refusal_code} == ArrowBlackboard.from_le_bytes(bad_input)
      end
    end

    test "enforces outer TLS termination and allowed internal ciphers at admit_boundary" do
      valid_wire = Base.decode16!(@valid_4k_hex, case: :lower)
      assert {:ok, expected_hdr} = ArrowBlackboard.decode(valid_wire)

      assert {:ok, ^expected_hdr} = ArrowBlackboard.admit_boundary(true, valid_wire)
      assert {:ok, ^expected_hdr} = ArrowBlackboard.admit_boundary(true, expected_hdr)
      assert {:error, @refusal_code} == ArrowBlackboard.admit_boundary(false, valid_wire)
      assert {:error, @refusal_code} == ArrowBlackboard.admit_boundary(false, expected_hdr)
      assert {:error, @refusal_code} == ArrowBlackboard.admit_boundary(nil, valid_wire)

      for cipher <- ["AES-256-GCM", "AES-256-GMAC"] do
        assert {:ok, ^expected_hdr} = ArrowBlackboard.admit_boundary(true, cipher, valid_wire)
        assert {:ok, ^expected_hdr} = ArrowBlackboard.admit_boundary(true, cipher, expected_hdr)
        assert {:error, @refusal_code} == ArrowBlackboard.admit_boundary(false, cipher, valid_wire)
      end

      for bad_cipher <- ["CHACHA20-POLY1305", "AES-128-GCM", "", nil, :aes] do
        assert {:error, @refusal_code} ==
                 ArrowBlackboard.admit_boundary(true, bad_cipher, valid_wire)
      end

      for vec <- @negative_vectors do
        bad_wire = Base.decode16!(vec.header_hex, case: :lower)
        assert {:error, @refusal_code} == ArrowBlackboard.admit_boundary(true, bad_wire)

        assert {:error, @refusal_code} ==
                 ArrowBlackboard.admit_boundary(true, "AES-256-GCM", bad_wire)
      end
    end
  end

  describe "validate_align64/1, validate_align128/1, and validate_prefix_64/1" do
    test "validate_align64/1 accepts 64-byte aligned u64 values and refuses others with 0xEB10" do
      for valid <- [0, 64, 128, 4096] do
        assert :ok == ArrowBlackboard.validate_align64(valid)
      end

      for invalid <- [1, 63, 65, -1, "x"] do
        assert {:error, @refusal_code} == ArrowBlackboard.validate_align64(invalid)
      end
    end

    test "validate_align128/1 accepts 128-byte aligned u64 values and refuses others with 0xEB10" do
      for valid <- [0, 128, 256, 4096] do
        assert :ok == ArrowBlackboard.validate_align128(valid)
      end

      for invalid <- [64, 192, 1, 127, 129, -1, "x"] do
        assert {:error, @refusal_code} == ArrowBlackboard.validate_align128(invalid)
      end
    end

    test "validate_prefix_64/1 accepts valid 64-byte AOSL prefix with trailing bytes and refuses invalid inputs with 0xEB10" do
      valid_min = Base.decode16!(@valid_min_hex, case: :lower)
      valid_4k = Base.decode16!(@valid_4k_hex, case: :lower)

      assert :ok == ArrowBlackboard.validate_prefix_64(valid_min <> <<1, 2, 3, 4>>)
      assert :ok == ArrowBlackboard.validate_prefix_64(valid_4k <> :binary.copy(<<0xAA>>, 16))

      bad_magic =
        @negative_vectors
        |> Enum.find(&(&1.id == :bad_magic))
        |> Map.fetch!(:header_hex)
        |> Base.decode16!(case: :lower)

      unaligned_offset =
        @negative_vectors
        |> Enum.find(&(&1.id == :unaligned_offset))
        |> Map.fetch!(:header_hex)
        |> Base.decode16!(case: :lower)

      for bad_input <- [
            <<>>,
            "AOSL",
            binary_part(valid_4k, 0, 63),
            bad_magic <> <<1, 2, 3, 4>>,
            unaligned_offset <> <<1, 2, 3, 4>>
          ] do
        assert {:error, @refusal_code} == ArrowBlackboard.validate_prefix_64(bad_input)
      end
    end
  end

  describe "align_up_64/1 and align_up_128/1" do
    test "align_up_64/1 rounds byte counts up to the next 64-byte boundary" do
      for {input, expected} <- [{0, 0}, {1, 64}, {63, 64}, {64, 64}, {65, 128}] do
        assert ArrowBlackboard.align_up_64(input) == expected
      end
    end

    test "align_up_128/1 rounds byte counts up to the next 128-byte boundary" do
      for {input, expected} <- [
            {0, 0},
            {1, 128},
            {64, 128},
            {127, 128},
            {128, 128},
            {129, 256}
          ] do
        assert ArrowBlackboard.align_up_128(input) == expected
      end
    end
  end

  describe "is_power_of_two_u64/1" do
    test "returns 0xFFFF_FFFF_FFFF_FFFF for u64 powers of two" do
      for input <- [1, 2, 64, 128, Bitwise.bsl(1, 63)] do
        assert ArrowBlackboard.is_power_of_two_u64(input) == 0xFFFF_FFFF_FFFF_FFFF
      end
    end

    test "returns 0 for zero and non-powers of two" do
      for input <- [0, 3, 63, 65, 0xFFFF_FFFF_FFFF_FFFF] do
        assert ArrowBlackboard.is_power_of_two_u64(input) == 0
      end
    end
  end

  describe "is_multiple_of_64_u64/1" do
    test "returns 0xFFFF_FFFF_FFFF_FFFF for u64 multiples of 64" do
      for input <- [0, 64, 128] do
        assert ArrowBlackboard.is_multiple_of_64_u64(input) == 0xFFFF_FFFF_FFFF_FFFF
      end
    end

    test "returns 0 for non-multiples of 64" do
      for input <- [1, 63, 65, 0xFFFF_FFFF_FFFF_FFFF] do
        assert ArrowBlackboard.is_multiple_of_64_u64(input) == 0
      end
    end
  end

  describe "is_multiple_of_128_u64/1" do
    test "returns 0xFFFF_FFFF_FFFF_FFFF for u64 multiples of 128" do
      for input <- [0, 128, 256] do
        assert ArrowBlackboard.is_multiple_of_128_u64(input) == 0xFFFF_FFFF_FFFF_FFFF
      end
    end

    test "returns 0 for non-multiples of 128" do
      for input <- [64, 1, 127, 129, 0xFFFF_FFFF_FFFF_FFFF] do
        assert ArrowBlackboard.is_multiple_of_128_u64(input) == 0
      end
    end
  end

  describe "is_nonzero_u64/1" do
    test "returns 0 for zero" do
      assert ArrowBlackboard.is_nonzero_u64(0) == 0
    end

    test "returns 0xFFFF_FFFF_FFFF_FFFF for non-zero u64 values" do
      for input <- [1, 2, 3, 4, 64, Bitwise.bsl(1, 63), 0xFFFF_FFFF_FFFF_FFFF] do
        assert ArrowBlackboard.is_nonzero_u64(input) == 0xFFFF_FFFF_FFFF_FFFF
      end
    end
  end

  describe "is_zero_u64/1" do
    test "returns 0xFFFF_FFFF_FFFF_FFFF for zero" do
      assert ArrowBlackboard.is_zero_u64(0) == 0xFFFF_FFFF_FFFF_FFFF
    end

    test "returns 0 for non-zero u64 values" do
      for input <- [1, 2, 3, 4, 64, Bitwise.bsl(1, 63), 0xFFFF_FFFF_FFFF_FFFF] do
        assert ArrowBlackboard.is_zero_u64(input) == 0
      end
    end
  end

  describe "max_u64/2" do
    test "returns the maximum of two u64 values" do
      for {a, b, expected} <- [
            {0, 0, 0},
            {0, 1, 1},
            {5, 3, 5},
            {0xFFFF_FFFF_FFFF_FFFE, 0xFFFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFFF}
          ] do
        assert ArrowBlackboard.max_u64(a, b) == expected
      end
    end
  end

  describe "min_u64/2" do
    test "returns the minimum of two u64 values" do
      for {a, b, expected} <- [
            {0, 0, 0},
            {0, 1, 0},
            {5, 3, 3},
            {0xFFFF_FFFF_FFFF_FFFE, 0xFFFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFFE}
          ] do
        assert ArrowBlackboard.min_u64(a, b) == expected
      end
    end
  end

  describe "clamp_u64/3" do
    test "clamps a u64 value within inclusive bounds" do
      for {val, lo, hi, expected} <- [
            {5, 10, 20, 10},
            {15, 10, 20, 15},
            {25, 10, 20, 20}
          ] do
        assert ArrowBlackboard.clamp_u64(val, lo, hi) == expected
      end
    end
  end

  describe "saturating_add_u64/2" do
    test "adds two u64 values and saturates at 0xFFFF_FFFF_FFFF_FFFF on overflow" do
      for {a, b, expected} <- [
            {0, 0, 0},
            {5, 7, 12},
            {0xFFFF_FFFF_FFFF_FFFF, 1, 0xFFFF_FFFF_FFFF_FFFF},
            {0xFFFF_FFFF_FFFF_FFFE, 10, 0xFFFF_FFFF_FFFF_FFFF}
          ] do
        assert ArrowBlackboard.saturating_add_u64(a, b) == expected
      end
    end
  end

  describe "saturating_sub_u64/2" do
    test "subtracts two u64 values and saturates at 0 on underflow" do
      for {a, b, expected} <- [
            {0, 0, 0},
            {10, 3, 7},
            {3, 10, 0},
            {0, 1, 0},
            {0xFFFF_FFFF_FFFF_FFFF, 0, 0xFFFF_FFFF_FFFF_FFFF},
            {0xFFFF_FFFF_FFFF_FFFF, 1, 0xFFFF_FFFF_FFFF_FFFE},
            {0, 0xFFFF_FFFF_FFFF_FFFF, 0}
          ] do
        assert ArrowBlackboard.saturating_sub_u64(a, b) == expected
      end
    end
  end

  describe "abs_diff_u64/2" do
    test "returns the absolute difference of two u64 values" do
      for {a, b, expected} <- [
            {0, 0, 0},
            {10, 3, 7},
            {3, 10, 7},
            {0, 0xFFFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFFF},
            {0xFFFF_FFFF_FFFF_FFFF, 0, 0xFFFF_FFFF_FFFF_FFFF},
            {0xFFFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFFF, 0}
          ] do
        assert ArrowBlackboard.abs_diff_u64(a, b) == expected
      end
    end
  end

  describe "is_even_u64/1 and is_odd_u64/1" do
    test "is_even_u64/1 returns strictly 1 for even u64 values and 0 for odd u64 values" do
      for {input, expected} <- [
            {0, 1},
            {1, 0},
            {2, 1},
            {63, 0},
            {64, 1},
            {0xFFFF_FFFF_FFFF_FFFE, 1},
            {0xFFFF_FFFF_FFFF_FFFF, 0}
          ] do
        assert ArrowBlackboard.is_even_u64(input) === expected
      end
    end

    test "is_odd_u64/1 returns strictly 1 for odd u64 values and 0 for even u64 values" do
      for {input, expected} <- [
            {0, 0},
            {1, 1},
            {2, 0},
            {63, 1},
            {64, 0},
            {0xFFFF_FFFF_FFFF_FFFE, 0},
            {0xFFFF_FFFF_FFFF_FFFF, 1}
          ] do
        assert ArrowBlackboard.is_odd_u64(input) === expected
      end
    end
  end

  describe "round_down_64/1 and round_down_128/1" do
    test "round_down_64/1 rounds u64 values down to the nearest 64-byte boundary" do
      for {input, expected} <- [
            {0, 0},
            {1, 0},
            {63, 0},
            {64, 64},
            {65, 64},
            {127, 64},
            {128, 128},
            {129, 128},
            {0xFFFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFC0}
          ] do
        assert ArrowBlackboard.round_down_64(input) == expected
      end
    end

    test "round_down_128/1 rounds u64 values down to the nearest 128-byte boundary" do
      for {input, expected} <- [
            {0, 0},
            {1, 0},
            {63, 0},
            {64, 0},
            {65, 0},
            {127, 0},
            {128, 128},
            {129, 128},
            {0xFFFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FF80}
          ] do
        assert ArrowBlackboard.round_down_128(input) == expected
      end
    end
  end

  describe "mask_if_u64/2" do
    test "returns value when mask is non-zero and 0 when mask is 0" do
      for {mask, value, expected} <- [
            {0, 0xDEAD, 0},
            {1, 0xDEAD, 0xDEAD},
            {0xFFFF_FFFF_FFFF_FFFF, 0xBEEF, 0xBEEF},
            {0, 0xFFFF_FFFF_FFFF_FFFF, 0},
            {1, 0xFFFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFFF}
          ] do
        assert ArrowBlackboard.mask_if_u64(mask, value) == expected
      end
    end
  end

  describe "mask_unless_u64/2" do
    test "returns value when mask is 0 and 0 when mask is non-zero" do
      for {mask, value, expected} <- [
            {0, 0xDEAD, 0xDEAD},
            {1, 0xDEAD, 0},
            {0xFFFF_FFFF_FFFF_FFFF, 0xBEEF, 0},
            {0, 0xFFFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFFF},
            {1, 0xFFFF_FFFF_FFFF_FFFF, 0}
          ] do
        assert ArrowBlackboard.mask_unless_u64(mask, value) == expected
      end
    end
  end

  describe "clear_lsb_u64/1 and isolate_lsb_u64/1" do
    test "clear_lsb_u64/1 clears the lowest set bit of u64 values" do
      for {input, expected} <- [
            {0, 0},
            {1, 0},
            {6, 4},
            {8, 0},
            {12, 8},
            {64, 0},
            {128, 0},
            {0xFFFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFFE}
          ] do
        assert ArrowBlackboard.clear_lsb_u64(input) == expected
      end
    end

    test "isolate_lsb_u64/1 isolates the lowest set bit of u64 values" do
      for {input, expected} <- [
            {0, 0},
            {1, 1},
            {6, 2},
            {8, 8},
            {12, 4},
            {64, 64},
            {128, 128},
            {0xFFFF_FFFF_FFFF_FFFF, 1}
          ] do
        assert ArrowBlackboard.isolate_lsb_u64(input) == expected
      end
    end
  end

  describe "set_bit_u64/2 and clear_bit_u64/2" do
    test "set_bit_u64/2 sets the target bit (mod-64 wrap for bit = 64)" do
      for {value, bit, expected} <- [
            {0, 0, 0x0000_0000_0000_0001},
            {0, 1, 0x0000_0000_0000_0002},
            {0, 7, 0x0000_0000_0000_0080},
            {0, 63, 0x8000_0000_0000_0000},
            # bit = 64 wraps mod 64 to bit 0
            {0, 64, 0x0000_0000_0000_0001},
            {0x0000_0000_0000_0001, 0, 0x0000_0000_0000_0001},
            {0x0000_0000_0000_0002, 64, 0x0000_0000_0000_0003}
          ] do
        assert ArrowBlackboard.set_bit_u64(value, bit) == expected
      end
    end

    test "clear_bit_u64/2 clears the target bit (mod-64 wrap for bit = 64)" do
      all_ones = 0xFFFF_FFFF_FFFF_FFFF

      for {value, bit, expected} <- [
            {all_ones, 0, 0xFFFF_FFFF_FFFF_FFFE},
            {all_ones, 1, 0xFFFF_FFFF_FFFF_FFFD},
            {all_ones, 7, 0xFFFF_FFFF_FFFF_FF7F},
            {all_ones, 63, 0x7FFF_FFFF_FFFF_FFFF},
            # bit = 64 wraps mod 64 to bit 0
            {all_ones, 64, 0xFFFF_FFFF_FFFF_FFFE},
            {0, 0, 0},
            {0x0000_0000_0000_0003, 64, 0x0000_0000_0000_0002}
          ] do
        assert ArrowBlackboard.clear_bit_u64(value, bit) == expected
      end
    end
  end

  describe "toggle_bit_u64/2 and test_bit_u64/2" do
    test "toggle_bit_u64/2 flips the target bit (mod-64 wrap for bit = 64)" do
      all_ones = 0xFFFF_FFFF_FFFF_FFFF

      for {value, bit, expected} <- [
            {0, 0, 0x0000_0000_0000_0001},
            {0, 1, 0x0000_0000_0000_0002},
            {0, 7, 0x0000_0000_0000_0080},
            {0, 63, 0x8000_0000_0000_0000},
            # bit = 64 wraps mod 64 to bit 0
            {0, 64, 0x0000_0000_0000_0001},
            {0x0000_0000_0000_0001, 0, 0},
            {0x0000_0000_0000_0003, 64, 0x0000_0000_0000_0002},
            {all_ones, 0, 0xFFFF_FFFF_FFFF_FFFE},
            {all_ones, 1, 0xFFFF_FFFF_FFFF_FFFD},
            {all_ones, 7, 0xFFFF_FFFF_FFFF_FF7F},
            {all_ones, 63, 0x7FFF_FFFF_FFFF_FFFF},
            # bit = 64 wraps mod 64 to bit 0
            {all_ones, 64, 0xFFFF_FFFF_FFFF_FFFE}
          ] do
        assert ArrowBlackboard.toggle_bit_u64(value, bit) == expected
      end
    end

    test "test_bit_u64/2 returns strictly 0 | 1 for the target bit (mod-64 wrap for bit = 64)" do
      all_ones = 0xFFFF_FFFF_FFFF_FFFF

      for {value, bit, expected} <- [
            {0, 0, 0},
            {0, 1, 0},
            {0, 7, 0},
            {0, 63, 0},
            # bit = 64 wraps mod 64 to bit 0
            {0, 64, 0},
            {0x0000_0000_0000_0001, 0, 1},
            {0x0000_0000_0000_0002, 1, 1},
            {0x0000_0000_0000_0080, 7, 1},
            {0x8000_0000_0000_0000, 63, 1},
            # bit = 64 wraps mod 64 to bit 0
            {0x0000_0000_0000_0001, 64, 1},
            {0x0000_0000_0000_0002, 64, 0},
            {all_ones, 0, 1},
            {all_ones, 1, 1},
            {all_ones, 7, 1},
            {all_ones, 63, 1},
            {all_ones, 64, 1}
          ] do
        assert ArrowBlackboard.test_bit_u64(value, bit) === expected
      end
    end
  end

  describe "rotl_u64/2 and rotr_u64/2" do
    test "rotl_u64/2 rotates u64 values left for n = 0, 1, 4, 8, 63, 64" do
      pattern = 0x0123_4567_89AB_CDEF

      for {value, n, expected} <- [
            {pattern, 0, 0x0123_4567_89AB_CDEF},
            {pattern, 1, 0x0246_8ACF_1357_9BDE},
            {pattern, 4, 0x1234_5678_9ABC_DEF0},
            {pattern, 8, 0x2345_6789_ABCD_EF01},
            {pattern, 63, 0x8091_A2B3_C4D5_E6F7},
            # n = 64 wraps mod 64 to 0
            {pattern, 64, 0x0123_4567_89AB_CDEF},
            {1, 0, 0x0000_0000_0000_0001},
            {1, 1, 0x0000_0000_0000_0002},
            {1, 4, 0x0000_0000_0000_0010},
            {1, 8, 0x0000_0000_0000_0100},
            {1, 63, 0x8000_0000_0000_0000},
            {1, 64, 0x0000_0000_0000_0001}
          ] do
        assert ArrowBlackboard.rotl_u64(value, n) == expected
      end
    end

    test "rotr_u64/2 rotates u64 values right for n = 0, 1, 4, 8, 63, 64" do
      pattern = 0x0123_4567_89AB_CDEF

      for {value, n, expected} <- [
            {pattern, 0, 0x0123_4567_89AB_CDEF},
            {pattern, 1, 0x8091_A2B3_C4D5_E6F7},
            {pattern, 4, 0xF012_3456_789A_BCDE},
            {pattern, 8, 0xEF01_2345_6789_ABCD},
            {pattern, 63, 0x0246_8ACF_1357_9BDE},
            # n = 64 wraps mod 64 to 0
            {pattern, 64, 0x0123_4567_89AB_CDEF},
            {0x8000_0000_0000_0000, 0, 0x8000_0000_0000_0000},
            {0x8000_0000_0000_0000, 1, 0x4000_0000_0000_0000},
            {0x8000_0000_0000_0000, 4, 0x0800_0000_0000_0000},
            {0x8000_0000_0000_0000, 8, 0x0080_0000_0000_0000},
            {0x8000_0000_0000_0000, 63, 0x0000_0000_0000_0001},
            {0x8000_0000_0000_0000, 64, 0x8000_0000_0000_0000}
          ] do
        assert ArrowBlackboard.rotr_u64(value, n) == expected
      end
    end

    test "rotl_u64/2 and rotr_u64/2 round-trip for n = 0, 1, 4, 8, 63, 64" do
      values = [
        0,
        1,
        0x8000_0000_0000_0000,
        0x0123_4567_89AB_CDEF,
        0xFFFF_FFFF_FFFF_FFFF
      ]

      for x <- values, n <- [0, 1, 4, 8, 63, 64] do
        assert ArrowBlackboard.rotr_u64(ArrowBlackboard.rotl_u64(x, n), n) == x
        assert ArrowBlackboard.rotl_u64(ArrowBlackboard.rotr_u64(x, n), n) == x
      end
    end
  end

  describe "swap_bytes_u64/1 and reverse_bits_u64/1" do
    test "swap_bytes_u64/1 reverses the byte order of u64 values" do
      for {input, expected} <- [
            {0, 0},
            {1, 0x0100_0000_0000_0000},
            {0x0123_4567_89AB_CDEF, 0xEFCD_AB89_6745_2301},
            {0xFFFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFFF}
          ] do
        assert ArrowBlackboard.swap_bytes_u64(input) == expected
      end
    end

    test "reverse_bits_u64/1 reverses the bit order of u64 values" do
      for {input, expected} <- [
            {0, 0},
            {1, 0x8000_0000_0000_0000},
            {0x0123_4567_89AB_CDEF, 0xF7B3_D591_E6A2_C480},
            {0xFFFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFFF}
          ] do
        assert ArrowBlackboard.reverse_bits_u64(input) == expected
      end
    end

    test "swap_bytes_u64/1 and reverse_bits_u64/1 are involutions" do
      values = [
        0,
        1,
        0x0123_4567_89AB_CDEF,
        0xFFFF_FFFF_FFFF_FFFF
      ]

      for x <- values do
        assert ArrowBlackboard.swap_bytes_u64(ArrowBlackboard.swap_bytes_u64(x)) == x
        assert ArrowBlackboard.reverse_bits_u64(ArrowBlackboard.reverse_bits_u64(x)) == x
      end
    end
  end

  describe "swap_halves_u64/1 and swap_nibbles_u64/1" do
    test "swap_halves_u64/1 swaps the upper and lower 32-bit halves of u64 values" do
      for {input, expected} <- [
            {0, 0},
            {1, 0x0000_0001_0000_0000},
            {0x0123_4567_89AB_CDEF, 0x89AB_CDEF_0123_4567},
            {0xFFFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFFF}
          ] do
        assert ArrowBlackboard.swap_halves_u64(input) == expected
      end
    end

    test "swap_nibbles_u64/1 swaps the two 4-bit nibbles in each byte of u64 values" do
      for {input, expected} <- [
            {0, 0},
            {1, 0x0000_0000_0000_0010},
            {0x0123_4567_89AB_CDEF, 0x1032_5476_98BA_DCFE},
            {0xFFFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFFF}
          ] do
        assert ArrowBlackboard.swap_nibbles_u64(input) == expected
      end
    end

    test "swap_halves_u64/1 and swap_nibbles_u64/1 are involutions" do
      values = [
        0,
        1,
        0x0123_4567_89AB_CDEF,
        0xFFFF_FFFF_FFFF_FFFF
      ]

      for x <- values do
        assert ArrowBlackboard.swap_halves_u64(ArrowBlackboard.swap_halves_u64(x)) == x
        assert ArrowBlackboard.swap_nibbles_u64(ArrowBlackboard.swap_nibbles_u64(x)) == x
      end
    end
  end

  describe "swap_pairs_u64/1 and swap_crumbs_u64/1" do
    test "swap_pairs_u64/1 swaps adjacent 1-bit pairs across u64 values" do
      for {input, expected} <- [
            {0, 0},
            {1, 0x0000_0000_0000_0002},
            {0x0123_4567_89AB_CDEF, 0x0213_8A9B_4657_CEDF},
            {0xFFFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFFF}
          ] do
        assert ArrowBlackboard.swap_pairs_u64(input) == expected
      end
    end

    test "swap_crumbs_u64/1 swaps the two 2-bit crumbs in each nibble of u64 values" do
      for {input, expected} <- [
            {0, 0},
            {1, 0x0000_0000_0000_0004},
            {0x0123_4567_89AB_CDEF, 0x048C_159D_26AE_37BF},
            {0xFFFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFFF}
          ] do
        assert ArrowBlackboard.swap_crumbs_u64(input) == expected
      end
    end

    test "swap_pairs_u64/1 and swap_crumbs_u64/1 are involutions" do
      values = [
        0,
        1,
        0x0123_4567_89AB_CDEF,
        0xFFFF_FFFF_FFFF_FFFF
      ]

      for x <- values do
        assert ArrowBlackboard.swap_pairs_u64(ArrowBlackboard.swap_pairs_u64(x)) == x
        assert ArrowBlackboard.swap_crumbs_u64(ArrowBlackboard.swap_crumbs_u64(x)) == x
      end
    end
  end

  describe "swap_bytes_16_u64/1 and swap_bytes_8_u64/1" do
    test "swap_bytes_16_u64/1 swaps adjacent 16-bit lanes within each 32-bit half" do
      for {input, expected} <- [
            {0, 0},
            {1, 0x0000_0000_0001_0000},
            {0x0123_4567_89AB_CDEF, 0x4567_0123_CDEF_89AB},
            {0xFFFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFFF}
          ] do
        assert ArrowBlackboard.swap_bytes_16_u64(input) == expected
      end
    end

    test "swap_bytes_8_u64/1 swaps adjacent bytes within each 16-bit lane" do
      for {input, expected} <- [
            {0, 0},
            {1, 0x0000_0000_0000_0100},
            {0x0123_4567_89AB_CDEF, 0x2301_6745_AB89_EFCD},
            {0xFFFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFFF}
          ] do
        assert ArrowBlackboard.swap_bytes_8_u64(input) == expected
      end
    end

    test "swap_bytes_16_u64/1 and swap_bytes_8_u64/1 are involutions" do
      values = [
        0,
        1,
        0x0123_4567_89AB_CDEF,
        0xFFFF_FFFF_FFFF_FFFF
      ]

      for x <- values do
        assert ArrowBlackboard.swap_bytes_16_u64(ArrowBlackboard.swap_bytes_16_u64(x)) == x
        assert ArrowBlackboard.swap_bytes_8_u64(ArrowBlackboard.swap_bytes_8_u64(x)) == x
      end
    end
  end

  describe "popcount_u64/1 and parity_u64/1" do
    test "popcount_u64/1 counts set bits in u64 values" do
      for {input, expected} <- [
            {0, 0},
            {1, 1},
            {3, 2},
            {0x0123_4567_89AB_CDEF, 32},
            {0xFFFF_FFFF_FFFF_FFFF, 64}
          ] do
        assert ArrowBlackboard.popcount_u64(input) == expected
      end
    end

    test "parity_u64/1 returns 1 for odd popcount and 0 for even popcount" do
      for {input, expected} <- [
            {0, 0},
            {1, 1},
            {3, 0},
            {0x0123_4567_89AB_CDEF, 0},
            {0xFFFF_FFFF_FFFF_FFFF, 0}
          ] do
        assert ArrowBlackboard.parity_u64(input) == expected
      end
    end
  end

  describe "popcount_even_u64/1 and has_single_bit_u64/1" do
    test "popcount_even_u64/1 returns 1 for even popcount and 0 for odd popcount" do
      for {input, expected} <- [
            {0, 1},
            {1, 0},
            {2, 0},
            {3, 1},
            {4, 0},
            {64, 0},
            {0xFFFF_FFFF_FFFF_FFFF, 1}
          ] do
        assert ArrowBlackboard.popcount_even_u64(input) === expected
      end
    end

    test "has_single_bit_u64/1 returns 0xFFFF_FFFF_FFFF_FFFF for single-bit u64 values and 0 otherwise" do
      for {input, expected} <- [
            {0, 0},
            {1, 0xFFFF_FFFF_FFFF_FFFF},
            {2, 0xFFFF_FFFF_FFFF_FFFF},
            {3, 0},
            {4, 0xFFFF_FFFF_FFFF_FFFF},
            {64, 0xFFFF_FFFF_FFFF_FFFF},
            {0xFFFF_FFFF_FFFF_FFFF, 0}
          ] do
        assert ArrowBlackboard.has_single_bit_u64(input) === expected
      end
    end
  end

  describe "popcount_odd_u64/1 and has_multiple_bits_u64/1" do
    test "popcount_odd_u64/1 returns 1 for odd popcount and 0 for even popcount" do
      for {input, expected} <- [
            {0, 0},
            {1, 1},
            {2, 1},
            {3, 0},
            {4, 1},
            {64, 1},
            {0xFFFF_FFFF_FFFF_FFFF, 0}
          ] do
        assert ArrowBlackboard.popcount_odd_u64(input) === expected
      end
    end

    test "has_multiple_bits_u64/1 returns 0xFFFF_FFFF_FFFF_FFFF for u64 values with multiple set bits and 0 otherwise" do
      for {input, expected} <- [
            {0, 0},
            {1, 0},
            {2, 0},
            {3, 0xFFFF_FFFF_FFFF_FFFF},
            {4, 0},
            {64, 0},
            {0xFFFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFFF}
          ] do
        assert ArrowBlackboard.has_multiple_bits_u64(input) === expected
      end
    end
  end

  describe "is_power_of_two_or_zero_u64/1 and isolate_lowest_bit_u64/1" do
    test "is_power_of_two_or_zero_u64/1 returns 0xFFFF_FFFF_FFFF_FFFF for zero and powers of two and 0 otherwise" do
      for {input, expected} <- [
            {0, 0xFFFF_FFFF_FFFF_FFFF},
            {1, 0xFFFF_FFFF_FFFF_FFFF},
            {2, 0xFFFF_FFFF_FFFF_FFFF},
            {3, 0},
            {4, 0xFFFF_FFFF_FFFF_FFFF},
            {64, 0xFFFF_FFFF_FFFF_FFFF},
            {0xFFFF_FFFF_FFFF_FFFF, 0}
          ] do
        assert ArrowBlackboard.is_power_of_two_or_zero_u64(input) === expected
      end
    end

    test "isolate_lowest_bit_u64/1 isolates the lowest set bit of u64 values" do
      for {input, expected} <- [
            {0, 0},
            {1, 1},
            {2, 2},
            {3, 1},
            {4, 4},
            {64, 64},
            {0xFFFF_FFFF_FFFF_FFFF, 1}
          ] do
        assert ArrowBlackboard.isolate_lowest_bit_u64(input) === expected
      end
    end
  end

  describe "algebraic complement invariants" do
    test "bit-predicate complements hold across representative u64 values" do
      values = [0, 1, 2, 3, 4, 64, 0x0123_4567_89AB_CDEF, 0xFFFF_FFFF_FFFF_FFFF]

      for x <- values do
        assert Bitwise.bxor(
                 ArrowBlackboard.popcount_even_u64(x),
                 ArrowBlackboard.popcount_odd_u64(x)
               ) === 1

        assert Bitwise.bxor(
                 ArrowBlackboard.is_zero_u64(x),
                 ArrowBlackboard.is_nonzero_u64(x)
               ) === 0xFFFF_FFFF_FFFF_FFFF

        assert Bitwise.bor(
                 ArrowBlackboard.has_single_bit_u64(x),
                 ArrowBlackboard.has_multiple_bits_u64(x)
               ) === ArrowBlackboard.is_nonzero_u64(x)

        assert Bitwise.band(
                 ArrowBlackboard.has_single_bit_u64(x),
                 ArrowBlackboard.has_multiple_bits_u64(x)
               ) === 0

        assert Bitwise.bxor(
                 ArrowBlackboard.is_power_of_two_or_zero_u64(x),
                 ArrowBlackboard.has_multiple_bits_u64(x)
               ) === 0xFFFF_FFFF_FFFF_FFFF
      end
    end
  end

  describe "alternating and 63-bit masks" do
    test "evaluates popcount, parity, multiple-bit, and power-of-two-or-zero predicates" do
      for {input, popcount, even, odd, multi, pow2_or_zero} <- [
            {0xAAAA_AAAA_AAAA_AAAA, 32, 1, 0, 0xFFFF_FFFF_FFFF_FFFF, 0},
            {0x5555_5555_5555_5555, 32, 1, 0, 0xFFFF_FFFF_FFFF_FFFF, 0},
            {0xFFFF_FFFF_FFFF_FFFE, 63, 0, 1, 0xFFFF_FFFF_FFFF_FFFF, 0}
          ] do
        assert ArrowBlackboard.popcount_u64(input) === popcount
        assert ArrowBlackboard.popcount_even_u64(input) === even
        assert ArrowBlackboard.popcount_odd_u64(input) === odd
        assert ArrowBlackboard.has_multiple_bits_u64(input) === multi
        assert ArrowBlackboard.is_power_of_two_or_zero_u64(input) === pow2_or_zero
      end
    end
  end

  describe "msb and hi-lo edge masks" do
    test "evaluates popcount, single-bit, multiple-bit, and isolate_lowest_bit predicates" do
      for {input, popcount, single, multi, isolate} <- [
            {0x8000_0000_0000_0000, 1, 0xFFFF_FFFF_FFFF_FFFF, 0, 0x8000_0000_0000_0000},
            {0x8000_0000_0000_0001, 2, 0, 0xFFFF_FFFF_FFFF_FFFF, 1},
            {0x0000_0000_8000_0000, 1, 0xFFFF_FFFF_FFFF_FFFF, 0, 0x0000_0000_8000_0000}
          ] do
        assert ArrowBlackboard.popcount_u64(input) === popcount
        assert ArrowBlackboard.has_single_bit_u64(input) === single
        assert ArrowBlackboard.has_multiple_bits_u64(input) === multi
        assert ArrowBlackboard.isolate_lowest_bit_u64(input) === isolate
      end
    end
  end

  describe "clear and isolate lsb partition law" do
    test "clear_lsb_u64/1 and isolate_lowest_bit_u64/1 partition x into disjoint halves" do
      values = [
        0,
        1,
        2,
        3,
        4,
        64,
        0x0123_4567_89AB_CDEF,
        0x8000_0000_0000_0000,
        0xFFFF_FFFF_FFFF_FFFF
      ]

      for x <- values do
        assert Bitwise.bor(
                 ArrowBlackboard.clear_lsb_u64(x),
                 ArrowBlackboard.isolate_lowest_bit_u64(x)
               ) === x

        assert Bitwise.band(
                 ArrowBlackboard.clear_lsb_u64(x),
                 ArrowBlackboard.isolate_lowest_bit_u64(x)
               ) === 0
      end
    end
  end

  describe "isolate_lowest_bit always yields pow2 or zero" do
    test "is_power_of_two_or_zero_u64/1 holds on isolate_lowest_bit_u64/1 output" do
      values = [
        0,
        1,
        2,
        3,
        4,
        64,
        0x0123_4567_89AB_CDEF,
        0x8000_0000_0000_0001,
        0xFFFF_FFFF_FFFF_FFFF
      ]

      for x <- values do
        assert ArrowBlackboard.is_power_of_two_or_zero_u64(
                 ArrowBlackboard.isolate_lowest_bit_u64(x)
               ) === 0xFFFF_FFFF_FFFF_FFFF
      end
    end
  end

  describe "clear_lsb reduces popcount by 1" do
    test "clear_lsb_u64/1 preserves 0 and reduces popcount by 1 for non-zero u64 values" do
      assert ArrowBlackboard.clear_lsb_u64(0) === 0

      values = [
        1,
        2,
        3,
        4,
        64,
        0x0123_4567_89AB_CDEF,
        0x8000_0000_0000_0001,
        0xFFFF_FFFF_FFFF_FFFF
      ]

      for x <- values do
        assert ArrowBlackboard.popcount_u64(ArrowBlackboard.clear_lsb_u64(x)) ===
                 ArrowBlackboard.popcount_u64(x) - 1
      end
    end
  end

  describe "clear_lsb drain equals popcount" do
    test "draining 0x0123_4567_89AB_CDEF with clear_lsb_u64/1 takes popcount steps" do
      value = 0x0123_4567_89AB_CDEF

      steps =
        value
        |> Stream.iterate(&ArrowBlackboard.clear_lsb_u64/1)
        |> Enum.take_while(&(&1 != 0))
        |> length()

      assert steps === ArrowBlackboard.popcount_u64(value)
      assert steps === 32
    end
  end

  describe "clear_lsb drain of u64_max equals 64" do
    test "draining 0xFFFF_FFFF_FFFF_FFFF with clear_lsb_u64/1 takes 64 steps" do
      steps =
        0xFFFF_FFFF_FFFF_FFFF
        |> Stream.iterate(&ArrowBlackboard.clear_lsb_u64/1)
        |> Enum.take_while(&(&1 != 0))
        |> length()

      assert steps === 64
    end
  end

  describe "isolate_lowest_bit idempotence" do
    test "isolate_lowest_bit_u64/1 is idempotent across representative u64 values" do
      values = [
        0,
        1,
        2,
        3,
        4,
        64,
        0x0123_4567_89AB_CDEF,
        0x8000_0000_0000_0001,
        0xFFFF_FFFF_FFFF_FFFF
      ]

      for x <- values do
        assert ArrowBlackboard.isolate_lowest_bit_u64(
                 ArrowBlackboard.isolate_lowest_bit_u64(x)
               ) === ArrowBlackboard.isolate_lowest_bit_u64(x)
      end
    end
  end

  describe "clear_lsb strictly decreases nonzero inputs" do
    test "clear_lsb_u64/1 strictly decreases nonzero u64 values" do
      values = [
        1,
        2,
        3,
        4,
        64,
        0x0123_4567_89AB_CDEF,
        0x8000_0000_0000_0001,
        0xFFFF_FFFF_FFFF_FFFF
      ]

      for x <- values do
        assert ArrowBlackboard.clear_lsb_u64(x) < x
      end
    end
  end

  describe "all 64 single-bit masks" do
    test "evaluates all 8 bit predicates for every single-bit u64 mask" do
      for bit <- 0..63 do
        x = Bitwise.bsl(1, bit)

        assert ArrowBlackboard.popcount_u64(x) === 1
        assert ArrowBlackboard.popcount_even_u64(x) === 0
        assert ArrowBlackboard.popcount_odd_u64(x) === 1
        assert ArrowBlackboard.has_single_bit_u64(x) === 0xFFFF_FFFF_FFFF_FFFF
        assert ArrowBlackboard.has_multiple_bits_u64(x) === 0
        assert ArrowBlackboard.is_power_of_two_or_zero_u64(x) === 0xFFFF_FFFF_FFFF_FFFF
        assert ArrowBlackboard.isolate_lowest_bit_u64(x) === x
        assert ArrowBlackboard.clear_lsb_u64(x) === 0
      end
    end
  end

  describe "adjacent 2-bit pairs" do
    test "evaluates all 8 bit predicates for every adjacent 2-bit u64 mask" do
      for bit <- 0..62 do
        x = Bitwise.bsl(3, bit)

        assert ArrowBlackboard.popcount_u64(x) === 2
        assert ArrowBlackboard.popcount_even_u64(x) === 1
        assert ArrowBlackboard.popcount_odd_u64(x) === 0
        assert ArrowBlackboard.has_single_bit_u64(x) === 0
        assert ArrowBlackboard.has_multiple_bits_u64(x) === 0xFFFF_FFFF_FFFF_FFFF
        assert ArrowBlackboard.is_power_of_two_or_zero_u64(x) === 0
        assert ArrowBlackboard.isolate_lowest_bit_u64(x) === Bitwise.bsl(1, bit)
        assert ArrowBlackboard.clear_lsb_u64(x) === Bitwise.bsl(1, bit + 1)
      end
    end
  end

  describe "adjacent 3-bit triples" do
    test "evaluates all 8 bit predicates for every adjacent 3-bit u64 mask" do
      for bit <- 0..61 do
        x = Bitwise.bsl(7, bit)

        assert ArrowBlackboard.popcount_u64(x) === 3
        assert ArrowBlackboard.popcount_even_u64(x) === 0
        assert ArrowBlackboard.popcount_odd_u64(x) === 1
        assert ArrowBlackboard.has_single_bit_u64(x) === 0
        assert ArrowBlackboard.has_multiple_bits_u64(x) === 0xFFFF_FFFF_FFFF_FFFF
        assert ArrowBlackboard.is_power_of_two_or_zero_u64(x) === 0
        assert ArrowBlackboard.isolate_lowest_bit_u64(x) === Bitwise.bsl(1, bit)
        assert ArrowBlackboard.clear_lsb_u64(x) === Bitwise.bsl(6, bit)
      end
    end
  end

  describe "deterministic 256-sample algebraic laws" do
    test "bit-predicate and lsb algebraic laws hold across 256 xorshift64 samples" do
      mask = 0xFFFF_FFFF_FFFF_FFFF

      samples =
        0x9E37_79B9_7F4A_7C15
        |> Stream.iterate(fn state ->
          s1 = Bitwise.band(Bitwise.bxor(state, Bitwise.bsl(state, 13)), mask)
          s2 = Bitwise.bxor(s1, Bitwise.bsr(s1, 7))
          Bitwise.band(Bitwise.bxor(s2, Bitwise.bsl(s2, 17)), mask)
        end)
        |> Enum.take(256)

      for x <- samples do
        assert Bitwise.bxor(
                 ArrowBlackboard.popcount_even_u64(x),
                 ArrowBlackboard.popcount_odd_u64(x)
               ) === 1

        assert Bitwise.bxor(
                 ArrowBlackboard.is_zero_u64(x),
                 ArrowBlackboard.is_nonzero_u64(x)
               ) === 0xFFFF_FFFF_FFFF_FFFF

        assert Bitwise.bor(
                 ArrowBlackboard.clear_lsb_u64(x),
                 ArrowBlackboard.isolate_lowest_bit_u64(x)
               ) === x

        assert Bitwise.band(
                 ArrowBlackboard.clear_lsb_u64(x),
                 ArrowBlackboard.isolate_lowest_bit_u64(x)
               ) === 0

        assert ArrowBlackboard.isolate_lowest_bit_u64(
                 ArrowBlackboard.isolate_lowest_bit_u64(x)
               ) === ArrowBlackboard.isolate_lowest_bit_u64(x)
      end
    end
  end

  describe "alignment boundary refusals (63, 65, 127, 129, 255, 257)" do
    @boundary_unaligned [63, 65, 127, 129, 255, 257]

    test "refuses unaligned boundary values on validate_align64/1 and validate_align128/1 with 0xEB10" do
      for value <- @boundary_unaligned do
        assert {:error, @refusal_code} == ArrowBlackboard.validate_align64(value)
        assert {:error, @refusal_code} == ArrowBlackboard.validate_align128(value)
      end
    end

    test "refuses unaligned boundary offsets and alignment_bytes on validate_slab/4 and new/3 with 0xEB10" do
      for value <- @boundary_unaligned do
        assert {:error, @refusal_code} == ArrowBlackboard.validate_slab(64, value, 1, 4096)
        assert {:error, @refusal_code} == ArrowBlackboard.validate_slab(value, 0, 1, 4096)
        assert {:error, @refusal_code} == ArrowBlackboard.new(value, 4096)
        assert {:error, @refusal_code} == ArrowBlackboard.new(0, 4096, alignment_bytes: value)
      end
    end

    test "returns 0 on branchless multiple-of-64 and multiple-of-128 checks for unaligned boundaries" do
      for value <- @boundary_unaligned do
        assert ArrowBlackboard.is_multiple_of_64_u64(value) == 0
        assert ArrowBlackboard.is_multiple_of_128_u64(value) == 0
      end
    end

    test "rounds unaligned boundary values strictly upward on align_up_64/1 and align_up_128/1" do
      for {value, expected_64, expected_128} <- [
            {63, 64, 128},
            {65, 128, 128},
            {127, 128, 128},
            {129, 192, 256},
            {255, 256, 256},
            {257, 320, 384}
          ] do
        assert ArrowBlackboard.align_up_64(value) == expected_64
        assert ArrowBlackboard.align_up_128(value) == expected_128
      end
    end
  end
end
