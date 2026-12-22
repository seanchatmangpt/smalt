/-!
# AoqWire.ExtractedEquiv (Standalone — NOT yet in `lakefile.toml` roots)

Equivalence obligations linking the future Lean2Ex-extracted shadow module
`AoqWire.Extracted.Wire261221` (from `/Users/sac/smalt/lib/smalt/aoq/wire_26_12_21.ex`)
against the authoritative Lean specification in `AoqWire.*`.

Status:
- **NOT** listed in `lakefile.toml` `roots` and **NOT** imported by `AoqWire.lean`,
  so `lake build` remains unaffected until `AoqWire/Extracted/Wire261221.lean` exists.
- Contains **zero** `sorry`, **zero** `axiom`, and **zero** stub definitions.

When `AoqWire/Extracted/Wire261221.lean` is generated:
1. Refactor or lower the non-pure-subset constructs in `wire_26_12_21.ex`
   (binary bit-syntax, `Bitwise.band`/`Bitwise.bnot`, `String.trim`, `Base.decode16`,
   `is_binary`/`byte_size`, `cond`, `Range`/`in`, `%__MODULE__{}` struct access).
2. Add `import AoqWire.Extracted.Wire261221` below and add `"AoqWire.ExtractedEquiv"`
   (and `"AoqWire.Extracted.Wire261221"`) to `lakefile.toml` `roots`.
3. Note the canonical field mapping documented in `wire_26_12_21.ex:10-23`:
   - Elixir `flags` (`0x18..0x1A`) maps to `AoqPrefix.profile_id` (`AoqWire.Profile.wireId`).
   - Elixir `kind`  (`0x1A..0x1C`) maps to `AoqPrefix.flags`      (`AoqWire.Codec.validateFlags`).

Planned theorem targets (to be uncommented & proved once extracted):

- `extracted_header_bytes_eq_prefix_len`:
    `Extracted.Wire261221.headerBytes = AoqWire.PREFIX_LEN` (192)
- `extracted_magic_eq_calver_expected`:
    big-endian uint32 of `Extracted.Wire261221.magic = AoqWire.CalVer.expectedMagic` (`0x414F5100`)
- `extracted_version_eq_calver_expected`:
    big-endian uint32 of `Extracted.Wire261221.version = AoqWire.CalVer.expectedCalver` (`0x26122100`)
- `extracted_profile_check_equiv`:
    profile acceptance on `0x18..0x1A` (Elixir `flags`) matches
    `{AoqWire.Profile.wireId .cnsa2Nss, AoqWire.Profile.wireId .euNatoHybrid}` (`0x0014`, `0x0015`)
- `extracted_flags_check_equiv`:
    bitmask check on `0x1A..0x1C` (Elixir `kind`) matches `AoqWire.Codec.validateFlags` (`0x000F` mask)
- `extracted_payload_len_equiv`:
    `payload_len ≤ 65536` matches `AoqWire.Codec.validatePayloadLen`
- `extracted_pccf_v2_len_equiv`:
    `Extracted.Wire261221.pccfV2Bytes = AoqWire.Envelope.pccfV2Len` (768)
    and length mismatch yields refusal code `0xE607`
- `extracted_decode_encode_roundtrip`:
    ∀ `h`, `encode h = .ok bin → decode bin = .ok h`
-/

import AoqWire.Header
import AoqWire.CalVer
import AoqWire.Profile
import AoqWire.Codec
import AoqWire.Envelope
-- Pending Lean2Ex output (do not enable until file exists):
-- import AoqWire.Extracted.Wire261221

namespace AoqWire.ExtractedEquiv

/-- Authoritative header byte length that the extracted module must match. -/
theorem spec_prefix_len_192 : AoqWire.PREFIX_LEN = 192 := rfl

/-- Authoritative `PccfV2` envelope length that the extracted module must match. -/
theorem spec_pccf_v2_len_768 : AoqWire.Envelope.pccfV2Len = 768 := by decide

end AoqWire.ExtractedEquiv
