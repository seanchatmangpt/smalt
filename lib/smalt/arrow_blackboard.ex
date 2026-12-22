defmodule Smalt.ArrowBlackboard do
  @moduledoc """
  Canonical 64-byte little-endian Arrow Blackboard header (`AOSL`) codec and
  `0.20.3` outer-TLS-termination -> internal Blackboard slab boundary.

  This module is pure Elixir with zero external dependencies and performs no
  external allocations.

  ## Wire layout (64 bytes, little-endian, 64-byte alignment contract)

  | Offset | Size | Field | Constraint |
  |--------|------|-------|------------|
  | `0..4` | 4 | `magic` | Exact bytes `"AOSL"` (`[0x41, 0x4F, 0x53, 0x4C]`) |
  | `4..8` | 4 | `flags` | `u32` LE, MUST equal `1` (`FLAG_ARROW_SLAB = 1 <<< 0`) |
  | `8..16` | 8 | `offset_bytes` | `u64` LE, MUST be a multiple of `64` |
  | `16..24` | 8 | `payload_len` | `u64` LE, MUST be `> 0` and `offset_bytes + payload_len <= 2^64 - 1` |
  | `24..32` | 8 | `alignment_bytes` | `u64` LE, MUST equal `64` |
  | `32..64` | 32 | `reserved` | `[u8; 32]`, MUST be all `0x00` |

  Any validation, framing, overflow, alignment, or boundary violation returns
  `{:error, 0xEB10}` (`60176`).

  ## Companion frame sizes & posture

    * `AoQ1 v4` header: `192` bytes (`3 × 64`)
    * `PccfV2` envelope: `768` bytes (`12 × 64`)
    * `AOD2` footer: `4800` bytes (`75 × 64`)
    * `wasm-strip` posture: density ONLY (never secrecy)
    * Lean core cross-reference: `ArrowBbCore` (`chatman-lean-core/lib/arrow_bb_core/`)
    * Standing: `PARTIAL_ALIVE`, `ga_eligible = false`
  """

  import Bitwise, only: [<<<: 2, band: 2, bnot: 1, bor: 2, bsr: 2, bxor: 2]

  @magic <<"AOSL">>
  @header_bytes 64
  @alignment_bytes 64
  @flag_arrow_slab 1 <<< 0
  @refusal_code 0xEB10
  @u64_max 0xFFFF_FFFF_FFFF_FFFF
  @zero_reserved <<0::256>>

  @aoq1_v4_header_bytes 192
  @pccf_v2_bytes 768
  @aod2_footer_bytes 4800

  @tls_profile "0.20.3"
  @allowed_internal_ciphers ["AES-256-GCM", "AES-256-GMAC"]

  @enforce_keys [:offset_bytes, :payload_len]
  defstruct magic: @magic,
            flags: @flag_arrow_slab,
            offset_bytes: 0,
            payload_len: 0,
            alignment_bytes: @alignment_bytes,
            reserved: @zero_reserved

  @typedoc "Canonical 64-byte `AOSL` Arrow Blackboard header."
  @type t :: %__MODULE__{
          magic: <<_::32>>,
          flags: non_neg_integer(),
          offset_bytes: non_neg_integer(),
          payload_len: non_neg_integer(),
          alignment_bytes: non_neg_integer(),
          reserved: <<_::256>>
        }

  @typedoc "Typed refusal returned on any `AOSL` or boundary violation (`60176`)."
  @type refusal :: {:error, 0xEB10}

  @doc "Canonical 4-byte `AOSL` magic (`<<0x41, 0x4F, 0x53, 0x4C>>`)."
  @spec magic() :: <<_::32>>
  def magic, do: @magic

  @doc "Exact canonical `AOSL` header size in bytes (`64`)."
  @spec header_bytes() :: 64
  def header_bytes, do: @header_bytes

  @doc "Required Blackboard slab alignment in bytes (`64`)."
  @spec alignment_bytes() :: 64
  def alignment_bytes, do: @alignment_bytes

  @doc "Required slab flag bit (`1 <<< 0 == 1`)."
  @spec flag_arrow_slab() :: 1
  def flag_arrow_slab, do: @flag_arrow_slab

  @doc "Refusal code returned on any `AOSL` or boundary violation (`0xEB10` / `60176`)."
  @spec refusal_code() :: 0xEB10
  def refusal_code, do: @refusal_code

  @doc "Companion `AoQ1 v4` header size in bytes (`192 = 3 × 64`)."
  @spec aoq1_v4_header_bytes() :: 192
  def aoq1_v4_header_bytes, do: @aoq1_v4_header_bytes

  @doc "Companion `PccfV2` envelope size in bytes (`768 = 12 × 64`)."
  @spec pccf_v2_bytes() :: 768
  def pccf_v2_bytes, do: @pccf_v2_bytes

  @doc "Companion `AOD2` archival footer size in bytes (`4800 = 75 × 64`)."
  @spec aod2_footer_bytes() :: 4800
  def aod2_footer_bytes, do: @aod2_footer_bytes

  @doc "Companion frame sizes in bytes (`AoQ1 v4`, `PccfV2`, `AOD2`)."
  @spec companion_frame_sizes() :: %{
          aoq1_v4_header: 192,
          pccf_v2: 768,
          aod2_footer: 4800
        }
  def companion_frame_sizes do
    %{
      aoq1_v4_header: @aoq1_v4_header_bytes,
      pccf_v2: @pccf_v2_bytes,
      aod2_footer: @aod2_footer_bytes
    }
  end

  @doc "Quarantined outer TLS termination profile identifier (`\"0.20.3\"`)."
  @spec tls_profile() :: String.t()
  def tls_profile, do: @tls_profile

  @doc "GA eligibility status for this boundary adapter (`false`)."
  @spec ga_eligible?() :: false
  def ga_eligible?, do: false

  @doc "Current verification standing for this boundary adapter (`:PARTIAL_ALIVE`)."
  @spec standing() :: :PARTIAL_ALIVE
  def standing, do: :PARTIAL_ALIVE

  @doc """
  Boundary posture descriptor for the `0.20.3` outer-TLS-termination -> internal
  Blackboard slab boundary.
  """
  @spec boundary_contract() :: map()
  def boundary_contract do
    %{
      tls_profile: @tls_profile,
      header_bytes: @header_bytes,
      alignment_bytes: @alignment_bytes,
      flag_arrow_slab: @flag_arrow_slab,
      refusal_code: @refusal_code,
      companion_frame_sizes: companion_frame_sizes(),
      wasm_strip_posture: :density_only,
      ga_eligible: false,
      standing: :PARTIAL_ALIVE
    }
  end

  @doc """
  Construct and validate a canonical `Smalt.ArrowBlackboard` header struct.

  Returns `{:ok, header}` or `{:error, 0xEB10}`.
  """
  @spec new(non_neg_integer(), pos_integer(), keyword()) :: {:ok, t()} | refusal()
  def new(offset_bytes, payload_len, opts \\ [])

  def new(offset_bytes, payload_len, opts) when is_list(opts) do
    header = %__MODULE__{
      magic: Keyword.get(opts, :magic, @magic),
      flags: Keyword.get(opts, :flags, @flag_arrow_slab),
      offset_bytes: offset_bytes,
      payload_len: payload_len,
      alignment_bytes: Keyword.get(opts, :alignment_bytes, @alignment_bytes),
      reserved: Keyword.get(opts, :reserved, @zero_reserved)
    }

    with :ok <- validate(header) do
      {:ok, header}
    end
  end

  def new(_offset_bytes, _payload_len, _opts), do: {:error, @refusal_code}

  @doc """
  Validate a 4-tuple slab descriptor `(alignment_bytes, offset_bytes, flags, payload_len)`.

  Returns `:ok` or `{:error, 0xEB10}`.
  """
  @spec validate_slab(term(), term(), term(), term()) :: :ok | refusal()
  def validate_slab(alignment_bytes, offset_bytes, flags, payload_len)
      when is_integer(alignment_bytes) and alignment_bytes == @alignment_bytes and
             is_integer(flags) and flags == @flag_arrow_slab and
             is_integer(offset_bytes) and offset_bytes >= 0 and offset_bytes <= @u64_max and
             rem(offset_bytes, @alignment_bytes) == 0 and
             is_integer(payload_len) and payload_len > 0 and payload_len <= @u64_max and
             offset_bytes + payload_len <= @u64_max do
    :ok
  end

  def validate_slab(_alignment_bytes, _offset_bytes, _flags, _payload_len),
    do: {:error, @refusal_code}

  @doc """
  Validate that a `u64` byte value (offset or size) is 64-byte aligned.

  Returns `:ok` or `{:error, 0xEB10}`.
  """
  @spec validate_align64(term()) :: :ok | refusal()
  def validate_align64(bytes)
      when is_integer(bytes) and bytes >= 0 and bytes <= @u64_max and
             rem(bytes, @alignment_bytes) == 0 do
    :ok
  end

  def validate_align64(_bytes), do: {:error, @refusal_code}

  @doc """
  Validate that a `u64` byte value (offset or size) is 128-byte aligned.

  Returns `:ok` or `{:error, 0xEB10}`.
  """
  @spec validate_align128(term()) :: :ok | refusal()
  def validate_align128(bytes)
      when is_integer(bytes) and bytes >= 0 and bytes <= @u64_max and
             rem(bytes, 128) == 0 do
    :ok
  end

  def validate_align128(_bytes), do: {:error, @refusal_code}

  @doc """
  Round a `u64` byte value up to the next 64-byte boundary (wrapping mod 2^64).

  Matches `ArrowBbCore.align_up_64/1`.
  """
  @spec align_up_64(non_neg_integer()) :: non_neg_integer()
  def align_up_64(n) when is_integer(n) do
    band(band(band(n, @u64_max) + 63, bnot(63)), @u64_max)
  end

  @doc """
  Round a `u64` byte value up to the next 128-byte boundary (wrapping mod 2^64).

  Matches `ArrowBbCore.align_up_128/1`.
  """
  @spec align_up_128(non_neg_integer()) :: non_neg_integer()
  def align_up_128(n) when is_integer(n) do
    band(band(band(n, @u64_max) + 127, bnot(127)), @u64_max)
  end

  @doc """
  Branchless check whether a `u64` integer is a power of two (wrapping mod 2^64).

  Returns `0xFFFF_FFFF_FFFF_FFFF` (`@u64_max`) if `x` mod 2^64 is a power of two,
  else `0`. Matches `ArrowBbCore.is_power_of_two_u64/1`.
  """
  @spec is_power_of_two_u64(non_neg_integer()) :: non_neg_integer()
  def is_power_of_two_u64(x) when is_integer(x) do
    v = band(x, @u64_max)
    nz = band(bsr(bor(v, band(-v, @u64_max)), 63), 1)
    d = band(v, band(v - 1, @u64_max))
    not_single_bit = band(bsr(bor(d, band(-d, @u64_max)), 63), 1)
    single_bit = band(not_single_bit - 1, @u64_max)
    band(band(-nz, @u64_max), single_bit)
  end

  @doc """
  Branchless check whether a `u64` integer is a multiple of 64 (wrapping mod 2^64).

  Returns `0xFFFF_FFFF_FFFF_FFFF` (`@u64_max`) if `band(band(n, @u64_max), 63) == 0`,
  else `0`. Matches `ArrowBbCore.is_multiple_of_64_u64/1`.
  """
  @spec is_multiple_of_64_u64(non_neg_integer()) :: non_neg_integer()
  def is_multiple_of_64_u64(n) when is_integer(n) do
    r = band(band(n, @u64_max), 63)
    is_zero = bsr(band(r - 1, @u64_max), 63)
    band(-is_zero, @u64_max)
  end

  @doc """
  Branchless check whether a `u64` integer is a multiple of 128 (wrapping mod 2^64).

  Returns `0xFFFF_FFFF_FFFF_FFFF` (`@u64_max`) if `band(band(n, @u64_max), 127) == 0`,
  else `0`. Matches `ArrowBbCore.is_multiple_of_128_u64/1`.
  """
  @spec is_multiple_of_128_u64(non_neg_integer()) :: non_neg_integer()
  def is_multiple_of_128_u64(n) when is_integer(n) do
    r = band(band(n, @u64_max), 127)
    is_zero = bsr(band(r - 1, @u64_max), 63)
    band(-is_zero, @u64_max)
  end

  @doc """
  Branchless check whether a `u64` integer is nonzero (wrapping mod 2^64).

  Returns `0xFFFF_FFFF_FFFF_FFFF` (`@u64_max`) if `band(x, @u64_max) != 0`,
  else `0`. Matches `ArrowBbCore.is_nonzero_u64/1`.
  """
  @spec is_nonzero_u64(non_neg_integer()) :: non_neg_integer()
  def is_nonzero_u64(x) when is_integer(x) do
    v = band(x, @u64_max)
    nz = band(bsr(bor(v, band(-v, @u64_max)), 63), 1)
    band(-nz, @u64_max)
  end

  @doc """
  Branchless check whether a `u64` integer is zero (wrapping mod 2^64).

  Returns `0xFFFF_FFFF_FFFF_FFFF` (`@u64_max`) if `band(x, @u64_max) == 0`,
  else `0`. Matches `ArrowBbCore.is_zero_u64/1`.
  """
  @spec is_zero_u64(non_neg_integer()) :: non_neg_integer()
  def is_zero_u64(x) when is_integer(x) do
    v = band(x, @u64_max)
    nz = band(bsr(bor(v, band(-v, @u64_max)), 63), 1)
    band(nz - 1, @u64_max)
  end

  @doc """
  Branchless maximum of two `u64`-masked integers (wrapping mod 2^64).

  Matches `ArrowBbCore.max_u64/2`.
  """
  @spec max_u64(non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def max_u64(a, b) when is_integer(a) and is_integer(b) do
    a = band(a, @u64_max)
    b = band(b, @u64_max)
    diff = band(a - b, @u64_max)
    not_a = band(bnot(a), @u64_max)
    eq_hi = band(bnot(bxor(a, b)), @u64_max)
    borrow = band(bsr(bor(band(not_a, b), band(eq_hi, diff)), 63), 1)
    mask = band(-borrow, @u64_max)
    band(bxor(a, band(bxor(b, a), mask)), @u64_max)
  end

  @doc """
  Branchless minimum of two `u64`-masked integers (wrapping mod 2^64).

  Matches `ArrowBbCore.min_u64/2`.
  """
  @spec min_u64(non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def min_u64(a, b) when is_integer(a) and is_integer(b) do
    a = band(a, @u64_max)
    b = band(b, @u64_max)
    diff = band(a - b, @u64_max)
    not_a = band(bnot(a), @u64_max)
    eq_hi = band(bnot(bxor(a, b)), @u64_max)
    borrow = band(bsr(bor(band(not_a, b), band(eq_hi, diff)), 63), 1)
    mask = band(-borrow, @u64_max)
    band(bxor(b, band(bxor(a, b), mask)), @u64_max)
  end

  @doc """
  Branchless clamp of a `u64`-masked integer `x` to `[lo, hi]` (wrapping mod 2^64).

  Matches `ArrowBbCore.clamp_u64/3`.
  """
  @spec clamp_u64(non_neg_integer(), non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def clamp_u64(x, lo, hi) when is_integer(x) and is_integer(lo) and is_integer(hi) do
    min_u64(max_u64(x, lo), hi)
  end

  @doc """
  Branchless saturating addition of two `u64`-masked integers.

  Returns `min(band(a, @u64_max) + band(b, @u64_max), @u64_max)`.
  Matches `ArrowBbCore.saturating_add_u64/2`.
  """
  @spec saturating_add_u64(non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def saturating_add_u64(a, b) when is_integer(a) and is_integer(b) do
    a = band(a, @u64_max)
    b = band(b, @u64_max)
    total = a + b
    sum = band(total, @u64_max)
    overflow = bsr(total, 64)
    mask = band(-overflow, @u64_max)
    bor(sum, mask)
  end

  @doc """
  Branchless saturating subtraction of two `u64`-masked integers.

  Returns `max(band(a, @u64_max) - band(b, @u64_max), 0)`.
  Matches `ArrowBbCore.saturating_sub_u64/2`.
  """
  @spec saturating_sub_u64(non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def saturating_sub_u64(a, b) when is_integer(a) and is_integer(b) do
    a = band(a, @u64_max)
    b = band(b, @u64_max)
    diff = a - b
    underflow = band(bsr(diff, 64), 1)
    keep_mask = band(underflow - 1, @u64_max)
    band(diff, keep_mask)
  end

  @doc """
  Branchless unsigned absolute difference of two `u64`-masked integers.

  Returns `|band(a, @u64_max) - band(b, @u64_max)|`.
  Matches `ArrowBbCore.abs_diff_u64/2`.
  """
  @spec abs_diff_u64(non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def abs_diff_u64(a, b) when is_integer(a) and is_integer(b) do
    saturating_sub_u64(a, b) + saturating_sub_u64(b, a)
  end

  @doc """
  Branchless check whether a `u64` integer is even.

  Returns `1` if `v` is even, else `0`. Matches `ArrowBbCore.is_even_u64/1`.
  """
  @spec is_even_u64(non_neg_integer()) :: 0 | 1
  def is_even_u64(v) when is_integer(v), do: Bitwise.bxor(band(v, 1), 1)

  @doc """
  Branchless check whether a `u64` integer is odd.

  Returns `1` if `v` is odd, else `0`. Matches `ArrowBbCore.is_odd_u64/1`.
  """
  @spec is_odd_u64(non_neg_integer()) :: 0 | 1
  def is_odd_u64(v) when is_integer(v), do: band(v, 1)

  @doc """
  Branchless round-down of a `u64`-masked integer to a 64-byte boundary.

  Matches `ArrowBbCore.round_down_64/1`.
  """
  @spec round_down_64(non_neg_integer()) :: non_neg_integer()
  def round_down_64(v) when is_integer(v), do: band(band(v, @u64_max), band(bnot(63), @u64_max))

  @doc """
  Branchless round-down of a `u64`-masked integer to a 128-byte ARM64 boundary.

  Matches `ArrowBbCore.round_down_128/1`.
  """
  @spec round_down_128(non_neg_integer()) :: non_neg_integer()
  def round_down_128(v) when is_integer(v), do: band(band(v, @u64_max), band(bnot(127), @u64_max))

  @doc """
  Branchless conditional mask: returns `band(val, @u64_max)` if `cond_val != 0`, else `0`.

  Matches `ArrowBbCore.mask_if_u64/2`.
  """
  @spec mask_if_u64(non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def mask_if_u64(cond_val, val) when is_integer(cond_val) and is_integer(val) do
    c = band(cond_val, @u64_max)
    nz = band(bsr(bor(c, band(-c, @u64_max)), 63), 1)
    mask = band(-nz, @u64_max)
    band(val, mask)
  end

  @doc """
  Branchless inverse conditional mask: returns `band(val, @u64_max)` if `cond_val == 0`, else `0`.

  Matches `ArrowBbCore.mask_unless_u64/2`.
  """
  @spec mask_unless_u64(non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def mask_unless_u64(cond_val, val) when is_integer(cond_val) and is_integer(val) do
    c = band(cond_val, @u64_max)
    nz = band(bsr(bor(c, band(-c, @u64_max)), 63), 1)
    mask = band(nz - 1, @u64_max)
    band(val, mask)
  end

  @doc """
  Branchless clear of the lowest set bit (`v & (v - 1)` masked to `u64`).

  Matches `ArrowBbCore.clear_lsb_u64/1`.
  """
  @spec clear_lsb_u64(non_neg_integer()) :: non_neg_integer()
  def clear_lsb_u64(v) when is_integer(v), do: band(band(v, @u64_max), band(v - 1, @u64_max))

  @doc """
  Branchless isolation of the lowest set bit (`v & (-v)` masked to `u64`).

  Matches `ArrowBbCore.isolate_lsb_u64/1`.
  """
  @spec isolate_lsb_u64(non_neg_integer()) :: non_neg_integer()
  def isolate_lsb_u64(v) when is_integer(v), do: band(band(v, @u64_max), band(-v, @u64_max))

  @doc """
  Branchless set bit at `bit & 63` (masked to `u64`).

  Matches `ArrowBbCore.set_bit_u64/2`.
  """
  @spec set_bit_u64(non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def set_bit_u64(v, bit) when is_integer(v) and is_integer(bit),
    do: bor(band(v, @u64_max), band(1 <<< band(bit, 63), @u64_max))

  @doc """
  Branchless clear bit at `bit & 63` (masked to `u64`).

  Matches `ArrowBbCore.clear_bit_u64/2`.
  """
  @spec clear_bit_u64(non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def clear_bit_u64(v, bit) when is_integer(v) and is_integer(bit),
    do: band(band(v, @u64_max), band(bnot(1 <<< band(bit, 63)), @u64_max))

  @doc """
  Branchless toggle bit at `bit & 63` (masked to `u64`).

  Matches `ArrowBbCore.toggle_bit_u64/2`.
  """
  @spec toggle_bit_u64(non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def toggle_bit_u64(v, bit) when is_integer(v) and is_integer(bit),
    do: bxor(band(v, @u64_max), band(1 <<< band(bit, 63), @u64_max))

  @doc """
  Branchless test bit at `bit & 63` (returns `1` if set, else `0`).

  Matches `ArrowBbCore.test_bit_u64/2`.
  """
  @spec test_bit_u64(non_neg_integer(), non_neg_integer()) :: 0 | 1
  def test_bit_u64(v, bit) when is_integer(v) and is_integer(bit),
    do: band(bsr(band(v, @u64_max), band(bit, 63)), 1)

  @doc """
  Branchless 64-bit rotate left by `n & 63`.

  Matches `ArrowBbCore.rotl_u64/2`.
  """
  @spec rotl_u64(non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def rotl_u64(v, n) when is_integer(v) and is_integer(n) do
    v = band(v, @u64_max)
    k = band(n, 63)
    band(bor(v <<< k, bsr(v, band(64 - k, 63))), @u64_max)
  end

  @doc """
  Branchless 64-bit rotate right by `n & 63`.

  Matches `ArrowBbCore.rotr_u64/2`.
  """
  @spec rotr_u64(non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def rotr_u64(v, n) when is_integer(v) and is_integer(n) do
    v = band(v, @u64_max)
    k = band(n, 63)
    band(bor(bsr(v, k), v <<< band(64 - k, 63)), @u64_max)
  end

  @doc """
  Branchless 64-bit byte swap (endianness reversal).

  Matches `ArrowBbCore.swap_bytes_u64/1`.
  """
  @spec swap_bytes_u64(non_neg_integer()) :: non_neg_integer()
  def swap_bytes_u64(v) when is_integer(v) do
    v = band(v, @u64_max)
    v = bor(bsr(band(v, 0xFF00_FF00_FF00_FF00), 8), band(v, 0x00FF_00FF_00FF_00FF) <<< 8)
    v = bor(bsr(band(v, 0xFFFF_0000_FFFF_0000), 16), band(v, 0x0000_FFFF_0000_FFFF) <<< 16)
    band(bor(bsr(v, 32), v <<< 32), @u64_max)
  end

  @doc """
  Branchless 64-bit bit reversal.

  Matches `ArrowBbCore.reverse_bits_u64/1`.
  """
  @spec reverse_bits_u64(non_neg_integer()) :: non_neg_integer()
  def reverse_bits_u64(v) when is_integer(v) do
    v = band(v, @u64_max)
    v = bor(bsr(band(v, 0xAAAA_AAAA_AAAA_AAAA), 1), band(v, 0x5555_5555_5555_5555) <<< 1)
    v = bor(bsr(band(v, 0xCCCC_CCCC_CCCC_CCCC), 2), band(v, 0x3333_3333_3333_3333) <<< 2)
    v = bor(bsr(band(v, 0xF0F0_F0F0_F0F0_F0F0), 4), band(v, 0x0F0F_0F0F_0F0F_0F0F) <<< 4)
    swap_bytes_u64(v)
  end

  @doc """
  Branchless swap of upper and lower 32-bit halves.

  Matches `ArrowBbCore.swap_halves_u64/1`.
  """
  @spec swap_halves_u64(non_neg_integer()) :: non_neg_integer()
  def swap_halves_u64(v) when is_integer(v), do: rotl_u64(v, 32)

  @doc """
  Branchless swap of nibbles within each byte.

  Matches `ArrowBbCore.swap_nibbles_u64/1`.
  """
  @spec swap_nibbles_u64(non_neg_integer()) :: non_neg_integer()
  def swap_nibbles_u64(v) when is_integer(v) do
    v = band(v, @u64_max)
    band(bor(bsr(band(v, 0xF0F0_F0F0_F0F0_F0F0), 4), band(v, 0x0F0F_0F0F_0F0F_0F0F) <<< 4), @u64_max)
  end

  @doc """
  Branchless swap of adjacent 1-bit pairs within each byte.

  Matches `ArrowBbCore.swap_pairs_u64/1`.
  """
  @spec swap_pairs_u64(non_neg_integer()) :: non_neg_integer()
  def swap_pairs_u64(v) when is_integer(v) do
    v = band(v, @u64_max)
    band(bor(bsr(band(v, 0xAAAA_AAAA_AAAA_AAAA), 1), band(v, 0x5555_5555_5555_5555) <<< 1), @u64_max)
  end

  @doc """
  Branchless swap of adjacent 2-bit crumbs within each nibble.

  Matches `ArrowBbCore.swap_crumbs_u64/1`.
  """
  @spec swap_crumbs_u64(non_neg_integer()) :: non_neg_integer()
  def swap_crumbs_u64(v) when is_integer(v) do
    v = band(v, @u64_max)
    band(bor(bsr(band(v, 0xCCCC_CCCC_CCCC_CCCC), 2), band(v, 0x3333_3333_3333_3333) <<< 2), @u64_max)
  end

  @doc """
  Branchless swap of adjacent 16-bit lanes within each 32-bit half.

  Matches `ArrowBbCore.swap_bytes_16_u64/1`.
  """
  @spec swap_bytes_16_u64(non_neg_integer()) :: non_neg_integer()
  def swap_bytes_16_u64(v) when is_integer(v) do
    v = band(v, @u64_max)
    band(bor(bsr(band(v, 0xFFFF_0000_FFFF_0000), 16), band(v, 0x0000_FFFF_0000_FFFF) <<< 16), @u64_max)
  end

  @doc """
  Branchless swap of adjacent bytes within each 16-bit lane.

  Matches `ArrowBbCore.swap_bytes_8_u64/1`.
  """
  @spec swap_bytes_8_u64(non_neg_integer()) :: non_neg_integer()
  def swap_bytes_8_u64(v) when is_integer(v) do
    v = band(v, @u64_max)
    band(bor(bsr(band(v, 0xFF00_FF00_FF00_FF00), 8), band(v, 0x00FF_00FF_00FF_00FF) <<< 8), @u64_max)
  end

  @doc """
  Branchless 64-bit population count (pure integer SWAR).

  Matches `ArrowBbCore.popcount_u64/1`.
  """
  @spec popcount_u64(non_neg_integer()) :: non_neg_integer()
  def popcount_u64(v) when is_integer(v) do
    x = band(v, @u64_max)
    x = band(x - band(bsr(x, 1), 0x5555_5555_5555_5555), @u64_max)
    x = band(band(x, 0x3333_3333_3333_3333) + band(bsr(x, 2), 0x3333_3333_3333_3333), @u64_max)
    x = band(x + bsr(x, 4), 0x0F0F_0F0F_0F0F_0F0F)
    bsr(band(x * 0x0101_0101_0101_0101, @u64_max), 56)
  end

  @doc """
  Branchless 64-bit parity (`popcount(v) & 1`, returns `0` or `1`).

  Matches `ArrowBbCore.parity_u64/1`.
  """
  @spec parity_u64(non_neg_integer()) :: 0 | 1
  def parity_u64(v) when is_integer(v), do: band(popcount_u64(v), 1)

  @doc """
  Branchless even-popcount predicate (`1` if popcount is even, else `0`).

  Matches `ArrowBbCore.popcount_even_u64/1`.
  """
  @spec popcount_even_u64(non_neg_integer()) :: 0 | 1
  def popcount_even_u64(v) when is_integer(v), do: bxor(parity_u64(v), 1)

  @doc """
  Branchless odd-popcount predicate (`1` if popcount is odd, else `0`).

  Matches `ArrowBbCore.popcount_odd_u64/1`.
  """
  @spec popcount_odd_u64(non_neg_integer()) :: 0 | 1
  def popcount_odd_u64(v) when is_integer(v), do: parity_u64(v)

  @doc """
  Branchless single-bit predicate (returns `@u64_max` iff `popcount(v) == 1`, else `0`).

  Matches `ArrowBbCore.has_single_bit_u64/1`.
  """
  @spec has_single_bit_u64(non_neg_integer()) :: non_neg_integer()
  def has_single_bit_u64(v) when is_integer(v) do
    d = band(bxor(popcount_u64(v), 1), @u64_max)
    nz = band(bsr(bor(d, band(-d, @u64_max)), 63), 1)
    band(nz - 1, @u64_max)
  end

  @doc """
  Multiple-bits predicate (returns `@u64_max` iff `popcount(v) > 1`, else `0`).

  Matches `ArrowBbCore.has_multiple_bits_u64/1`.
  """
  @spec has_multiple_bits_u64(non_neg_integer()) :: non_neg_integer()
  def has_multiple_bits_u64(v) when is_integer(v),
    do: if(popcount_u64(v) > 1, do: @u64_max, else: 0)

  @doc """
  Power-of-two-or-zero predicate (returns `@u64_max` iff `popcount(v) <= 1`, else `0`).

  Matches `ArrowBbCore.is_power_of_two_or_zero_u64/1`.
  """
  @spec is_power_of_two_or_zero_u64(non_neg_integer()) :: non_neg_integer()
  def is_power_of_two_or_zero_u64(v) when is_integer(v),
    do: if(popcount_u64(v) <= 1, do: @u64_max, else: 0)

  @doc """
  Isolate the lowest set bit of a 64-bit unsigned integer (returns `0` if `v == 0`).

  Matches `ArrowBbCore.isolate_lowest_bit_u64/1`.
  """
  @spec isolate_lowest_bit_u64(non_neg_integer()) :: non_neg_integer()
  def isolate_lowest_bit_u64(v) when is_integer(v), do: isolate_lsb_u64(v)

  @doc """
  Validate that a binary begins with a canonical 64-byte little-endian `AOSL`
  (`0x414F534C`) Arrow Blackboard prefix header.

  Returns `:ok` or `{:error, 0xEB10}`.
  """
  @spec validate_prefix_64(term()) :: :ok | refusal()
  def validate_prefix_64(<<prefix::binary-size(@header_bytes), _rest::binary>>) do
    case decode(prefix) do
      {:ok, _header} -> :ok
      {:error, @refusal_code} -> {:error, @refusal_code}
    end
  end

  def validate_prefix_64(_raw), do: {:error, @refusal_code}

  @doc """
  Validate a `%Smalt.ArrowBlackboard{}` struct or equivalent map.

  Returns `:ok` or `{:error, 0xEB10}`.
  """
  @spec validate(term()) :: :ok | refusal()
  def validate(%{
        magic: @magic,
        flags: flags,
        offset_bytes: offset_bytes,
        payload_len: payload_len,
        alignment_bytes: alignment_bytes,
        reserved: @zero_reserved
      }) do
    validate_slab(alignment_bytes, offset_bytes, flags, payload_len)
  end

  def validate(_other), do: {:error, @refusal_code}

  @doc """
  Encode a validated header into its canonical 64-byte little-endian wire binary.

  Returns `{:ok, <<_::512>>}` or `{:error, 0xEB10}`.
  """
  @spec encode(term()) :: {:ok, <<_::512>>} | refusal()
  def encode(header) do
    case validate(header) do
      :ok ->
        wire = <<
          @magic::binary,
          header.flags::little-unsigned-32,
          header.offset_bytes::little-unsigned-64,
          header.payload_len::little-unsigned-64,
          header.alignment_bytes::little-unsigned-64,
          @zero_reserved::binary
        >>

        {:ok, wire}

      {:error, @refusal_code} ->
        {:error, @refusal_code}
    end
  end

  @doc "Alias for `encode/1`."
  @spec to_le_bytes(term()) :: {:ok, <<_::512>>} | refusal()
  def to_le_bytes(header), do: encode(header)

  @doc """
  Decode and validate an exact 64-byte little-endian `AOSL` header binary.

  Rejects non-binaries, lengths other than `64` bytes, non-`AOSL` magic,
  flags other than `1`, unaligned offsets, zero payload length, `u64` offset +
  length overflow, alignment other than `64`, and non-zero reserved slack with
  `{:error, 0xEB10}`.
  """
  @spec decode(term()) :: {:ok, t()} | refusal()
  def decode(
        <<
          magic::binary-size(4),
          flags::little-unsigned-32,
          offset_bytes::little-unsigned-64,
          payload_len::little-unsigned-64,
          alignment_bytes::little-unsigned-64,
          reserved::binary-size(32)
        >>
      ) do
    header = %__MODULE__{
      magic: magic,
      flags: flags,
      offset_bytes: offset_bytes,
      payload_len: payload_len,
      alignment_bytes: alignment_bytes,
      reserved: reserved
    }

    with :ok <- validate(header) do
      {:ok, header}
    end
  end

  def decode(_other), do: {:error, @refusal_code}

  @doc "Alias for `decode/1`."
  @spec from_le_bytes(term()) :: {:ok, t()} | refusal()
  def from_le_bytes(raw), do: decode(raw)

  @doc """
  Enforce the `0.20.3` outer-TLS-termination -> internal Blackboard slab
  boundary over a 64-byte `AOSL` binary or `%Smalt.ArrowBlackboard{}` header.

  Requires `outer_tls_terminated == true`; any boundary violation or malformed
  header returns `{:error, 0xEB10}`.
  """
  @spec admit_boundary(term(), term()) :: {:ok, t()} | refusal()
  def admit_boundary(true, raw) when is_binary(raw), do: decode(raw)

  def admit_boundary(true, %__MODULE__{} = header) do
    with :ok <- validate(header) do
      {:ok, header}
    end
  end

  def admit_boundary(_outer_tls_terminated, _header), do: {:error, @refusal_code}

  @doc """
  Enforce the `0.20.3` outer-TLS-termination -> internal Blackboard slab
  boundary with an explicit internal cipher check (`"AES-256-GCM"` or
  `"AES-256-GMAC"`).

  Any violation returns `{:error, 0xEB10}`.
  """
  @spec admit_boundary(term(), term(), term()) :: {:ok, t()} | refusal()
  def admit_boundary(true, cipher, header) when is_binary(cipher) do
    if String.trim(cipher) in @allowed_internal_ciphers do
      admit_boundary(true, header)
    else
      {:error, @refusal_code}
    end
  end

  def admit_boundary(_outer_tls_terminated, _cipher, _header), do: {:error, @refusal_code}
end
