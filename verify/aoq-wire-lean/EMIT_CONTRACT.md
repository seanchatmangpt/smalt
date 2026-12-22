# `AoqWire` Emit Contract (Lean 4 → `#![no_std]` Rust & Pure Elixir)

Authoritative mapping from the Lean 4 specification under
[`AoqWire/`](file:///Users/sac/smalt/verify/aoq-wire-lean/AoqWire) to its two
runtime projections:

- **Rust (`#![no_std]`, `#![forbid(unsafe_code)]`, zero heap allocation):**
  [`crates/aoq-wire/src/lib.rs`](file:///Users/sac/smalt/crates/aoq-wire/src/lib.rs)
- **Pure Elixir (zero NIF dependency for header codec, zero Python):**
  [`lib/smalt/aoq/wire_26_12_21.ex`](file:///Users/sac/smalt/lib/smalt/aoq/wire_26_12_21.ex)

> **Uses only `lean2ex` (no legacy standalone extractor runtime, bridge, or dependency)**
> in `verify/aoq-wire-lean`, `crates/aoq-wire`, or `lib/smalt/aoq`.
> `mix.exs` is unmodified.

---

## 1. Module-to-Target Mapping

| Lean 4 Module | Key Definitions & Theorems | Rust (`crates/aoq-wire/src/lib.rs`) | Pure Elixir (`Smalt.Aoq.Wire261221`) |
| --- | --- | --- | --- |
| [`AoqWire/Header.lean`](file:///Users/sac/smalt/verify/aoq-wire-lean/AoqWire/Header.lean) | `BASE_HEADER_LEN = 64`, `PREFIX_LEN = 192`, `AAD_LEN = 176`, `MAX_PAYLOAD_LEN = 65536`, `MORSEL_SIZE = 64`, offsets `OFF_MAGIC`..`OFF_LABEL_BIND`, `prefix_eq_three_lines`, `aad_eq_prefix_minus_tag`, `off_*_aligned`, `checkAlignment` / `checkAlignment_sound` | `AOQ_PREFIX_LEN = 192`, `AOQ_AAD_LEN = 176`, `AOQ_MAX_PAYLOAD = 65_536`, `AoqPrefix`, `AoqPrefix::decode`, `AoqPrefix::encode`, `AoqPrefix::check_alignment` | `@header_bytes 192`, `@slot256_bytes 256`, `@max_payload 65_536`, `header_bytes/0`, `slot256_bytes/0`, `decode/1`, `encode/1`, `decode_hex/1`, `check_alignment/2` |
| [`AoqWire/CalVer.lean`](file:///Users/sac/smalt/verify/aoq-wire-lean/AoqWire/CalVer.lean) | `expectedMagic = 0x414F5100` (`"AOQ\0"`), `expectedCalver = 0x26122100`, `legacyMagic1QOA`, `legacyMagicAOQ1`, `validateMagic`, `validateCalver`, `reject_1QOA`, `reject_AOQ1`, `reject_legacy_v3`, `reject_legacy_v4` | `AOQ_MAGIC = *b"AOQ\0"`, `AOQ_CALVER_BCD = 0x2612_2100`, `WireError::BadMagic`, `WireError::BadCalver`, `ct_magic_ok`, `ct_calver_ok` | `@magic <<0x41, 0x4F, 0x51, 0x00>>`, `@version <<0x26, 0x12, 0x21, 0x00>>`, `magic/0`, `version/0` |
| [`AoqWire/Codec.lean`](file:///Users/sac/smalt/verify/aoq-wire-lean/AoqWire/Codec.lean) | `flagKnownMask = 0x000F`, `WireError.{badFlags, payloadTooLarge}`, `validateFlags`, `validatePayloadLen`, `accept_flag_0x0001`, `reject_flag_0xFFF0`, `accept_len_65536`, `reject_len_65537` | `FLAG_KNOWN_MASK = 0x000F`, `WireError::UnknownFlags`, `WireError::PayloadTooLarge`, `ct_flags_ok`, `ct_payload_len_ok` | `@flag_known_mask 0x000F`, `@max_payload 65_536` (checked in `decode/1` `cond`) |
| [`AoqWire/Profile.lean`](file:///Users/sac/smalt/verify/aoq-wire-lean/AoqWire/Profile.lean) | `Profile.{cnsa2Nss, euNatoHybrid}`, `wireId` (`0x0014`, `0x0015`), `Alg`, `allowed`, `cnsa2_ne_euNato`, `cnsa2_forbids_*` (4 non-CNSA2 exclusion theorems), `profiles_disjoint`, `euNato_forbids_*`, `*_always_forbidden` (legacy-hash ban on both `0x0014` and `0x0015`) | `PROFILE_CNSA2_NSS = 0x0014`, `PROFILE_EU_NATO_HYBRID = 0x0015`, `WireError::BadProfile`, `ct_profile_ok` | `@profile_cnsa2_nss 0x0014`, `@profile_eu_nato_hybrid 0x0015` (checked in `decode/1` on `flags` field at `0x18..0x1A`) |
| [`AoqWire/Nonce.lean`](file:///Users/sac/smalt/verify/aoq-wire-lean/AoqWire/Nonce.lean) | `errReplay = 0xE104`, `Nonce`, `Watermark`, `Refusal.replay`, `admit`, `coldRestart`, `coldRestart_strict_mono`, `admit_replay_refuses` (reuses `ChatmanCore.Watermark`) | Encoded on wire as `lease_epoch` (`0x08..0x10`) and `frame_seq` (`0x10..0x18`); replay admission enforced by caller watermark state | Decoded as `sequence` (`0x08..0x10`) and `timestamp` (`0x10..0x18`) |
| [`AoqWire/Envelope.lean`](file:///Users/sac/smalt/verify/aoq-wire-lean/AoqWire/Envelope.lean) | `pccfV2Len = 12 * 64` (768), `aod2Len = 75 * 64` (4800), `pccfV2_eq_768`, `pccfV2_split` (`256 + 512`, `704 + 64`), `aod2_eq_4800`, `SigScheme.lmsVerifyOnly` (`0x02` verify-only), `scheme_0x02_only`, `scheme_0x01_none` | Constant-size contract; no signing API for LMS | `@pccf_v2_bytes 768`, `@refusal_pccf_v2_mismatch 0xE607`, `pccf_v2_bytes/0`, `refusal_code_pccf_v2_mismatch/0` |
| [`AoqWire/Bounds.lean`](file:///Users/sac/smalt/verify/aoq-wire-lean/AoqWire/Bounds.lean) | `deferredColdFlightBytes = 10547 ≤ initcwnd10Bytes = 14600`, `ws4ChunkCount = 256`, `ws4ChunkSize = 65536`, `ws4FrameCount = 257`, `ws4HeaderBytes = 192`, `ws4_payload_eq_16mib`, `ws4_header_overhead_eq = 49344`, `u64Max`, `u64AddChecked` (reuses `ChatmanCore.Bounds`) | Checked arithmetic in `AoqPrefix::check_alignment` (`usize::checked_add`); fixed `AOQ_MAX_PAYLOAD = 65_536` | Exact integer framing bounds; `@header_bytes 192`, `@max_payload 65_536` |

---

## 2. 192-Byte (`0xC0`) Wire Prefix Field Mapping

All multi-byte integers are big-endian unsigned. Total prefix length is
`3 × 64 = 192` bytes; AAD length is `192 - 16 = 176` bytes.

| Offset | Size | Lean (`AoqWire.Header`) | Rust (`AoqPrefix`) | Elixir (`Wire261221`) | Constraint |
| --- | --- | --- | --- | --- | --- |
| `0x00..0x04` | 4 B | `OFF_MAGIC` | `AOQ_MAGIC` | `magic` | `0x414F5100` (`b"AOQ\0"`) |
| `0x04..0x08` | 4 B | `OFF_CALVER` | `AOQ_CALVER_BCD` | `version` | `0x26122100` (BCD 26.12.21.00) |
| `0x08..0x10` | 8 B | `OFF_LEASE_EPOCH` | `lease_epoch: u64` | `sequence` | 8-byte aligned; `Nonce.leaseEpoch` |
| `0x10..0x18` | 8 B | `OFF_FRAME_SEQ` | `frame_seq: u64` | `timestamp` | 8-byte aligned; `Nonce.frameSeq` |
| `0x18..0x1A` | 2 B | `OFF_PROFILE_ID` | `profile_id: u16` | `flags` | `0x0014` \| `0x0015` (see note below) |
| `0x1A..0x1C` | 2 B | `OFF_FLAGS` | `flags: u16` | `kind` | `(v &&& ~~~0x000F) == 0` |
| `0x1C..0x20` | 4 B | `OFF_PAYLOAD_LEN` | `payload_len: u32` | `payload_len` | `0..=65_536` |
| `0x20..0x24` | 4 B | `OFF_GLEIF_ELF` | `gleif_elf: [u8; 4]` | `tag` | ISO 20275 ASCII `[A-Z0-9]{4}` |
| `0x24..0x30` | 12 B | `OFF_AEAD_IV` | `aead_iv: [u8; 12]` | `nonce` | AES-256-GCM/GMAC IV |
| `0x30..0x40` | 16 B | `OFF_PREFIX_TAG` | `prefix_tag: [u8; 16]` | `session_id` | GMAC tag over 176 B AAD |
| `0x40..0x80` | 64 B | `OFF_SLAB_SHA512` | `slab_sha512: [u8; 64]` | `sig_block` | FIPS 180-4 SHA-512 (full 64 B) |
| `0x80..0xA0` | 32 B | `OFF_LEASE_NONCE` | `lease_nonce: [u8; 32]` | `digest_a` | Lease nonce |
| `0xA0..0xC0` | 32 B | `OFF_LABEL_BIND` | `label_binding: [u8; 32]` | `digest_b` | Label binding |

> **Field-name divergence note (`0x18..0x1C`):** Per
> `lib/smalt/aoq/wire_26_12_21.ex:10-23`, Elixir struct field `flags` occupies
> `0x18..0x1A` and corresponds to `AoqPrefix.profile_id` (`AoqWire.Profile.wireId`),
> while Elixir struct field `kind` occupies `0x1A..0x1C` and corresponds to
> `AoqPrefix.flags` (`AoqWire.Codec.validateFlags`). Any code generator or
> equivalence proof must preserve this byte-offset mapping.

---

## 3. Target-Specific Emission Invariants

### Rust (`crates/aoq-wire`)
- Must remain `#![no_std]` and `#![forbid(unsafe_code)]` with zero external crate dependencies.
- `AoqPrefix::decode` and `AoqPrefix::encode` perform zero heap allocations and never panic on untrusted input.
- Constant-time validators (`validate_header_ct`, `ct_profile_ok`, `ct_flags_ok`, `ct_payload_len_ok`, `ct_calver_ok`, `ct_magic_ok`, `ct_gleif_elf_ok`) use branchless bitmasks with `core::hint::black_box`:
  - `validate_header_ct` returns `0` iff all header fields are valid, else `0xE812`.
  - Individual `ct_*_ok` predicates return `0xFFFF_FFFF_FFFF_FFFF` on accept, else `0`.
- `gleif_elf` ASCII `[A-Z0-9]{4}` validation is enforced in Rust (`WireError::BadGleifElf`, `validate_header_ct`, `ct_gleif_elf_ok`).

### Pure Elixir (`Smalt.Aoq.Wire261221`)
- Pure binary pattern-matching codec with zero NIF requirement on the header path and zero Python runtime.
- `PccfV2` envelope length mismatch returns canonical refusal code `0xE607` (leaving `0xE501` untouched).
- `slot256_bytes/0` exposes the `256`-byte (`2 × 128 B` ARM64 cacheline-aligned) slot size.

---

## 4. `Audit.lean:68` SHA-512 Immutability & Governance

[`AoqWire/Audit.lean`](file:///Users/sac/smalt/verify/aoq-wire-lean/AoqWire/Audit.lean)
is **immutable** under this contract. Line 68 pins the `#print axioms` audit for
the `0x0014` (`cnsa2-nss`) forbidden-hash theorem in `AoqWire/Profile.lean`,
confirming that only SHA-512-family / CNSA 2.0 primitives (`sha512`,
`hkdfSha512`, `aes256Gcm`, `aes256Gmac`, `mlKem1024`, `mlDsa87`,
`lmsVerifyOnly`) are admitted under `cnsa2Nss`, and that the 3 `0x0015`-only
algorithms (`.mlDsa65`, `.mlKem768`, `.slhDsa`) are rejected under `0x0014`
with `profiles_disjoint` separating `0x0014` from `0x0015`, while the legacy
hash is forbidden under both `0x0014` and `0x0015`.

- Do **not** edit `AoqWire/Audit.lean` when updating emitters or projections.
- Keep banned algorithm tokens strictly inside explicit ban rules/theorems and audit pins (`Profile.lean`, `Audit.lean`, refusal gates).
- Emit full 64-byte (128 lowercase hex char) `sha512:` digests only; never truncate or relabel.

---

## 5. Pending Extraction Equivalence

[`AoqWire/ExtractedEquiv.lean`](file:///Users/sac/smalt/verify/aoq-wire-lean/AoqWire/ExtractedEquiv.lean)
records the standalone equivalence obligations linking a future
`AoqWire.Extracted.Wire261221` shadow module back to `AoqWire.*`. It is
intentionally excluded from `lakefile.toml` `roots` until that generated file
exists, and contains zero `sorry` or `axiom` declarations.
