# aoq-wire

Canonical `#![no_std]`, `#![forbid(unsafe_code)]`, zero-dependency, zero-heap, crypto-free 192-byte (`0xC0`) wire-framing leaf crate for **AoQ v26.12.21**.

## Properties

- `#![no_std]` — no standard library required; zero heap allocations
- `#![forbid(unsafe_code)]` — safe Rust only
- Zero dependencies — empty `[dependencies]` in `Cargo.toml`
- CalVer `26.12.21` — BCD-encoded `u32` constant `AOQ_CALVER_BCD = 0x2612_2100`
- Fixed 192-byte (`0xC0`) big-endian layout (3 × 64 B cachelines), 176-byte AAD, max payload `65_536` B
- Zero legacy `fnv1a32`

## Profiles

| Constant | Value | Name |
| --- | --- | --- |
| `PROFILE_CNSA2_NSS` | `0x0014` | `cnsa2-nss` |
| `PROFILE_EU_NATO_HYBRID` | `0x0015` | `eu-nato-hybrid` |

All other `profile_id` values fail closed with `WireError::BadProfile`.

## 192 B Big-Endian Layout

| Offset | Field | Type | Value / Constraint |
| --- | --- | --- | --- |
| `0x00..0x04` | `magic` | `[u8; 4]` | `b"AOQ\0"` |
| `0x04..0x08` | `calver` | `u32` BE | `0x2612_2100` (BCD `26.12.21.00`) |
| `0x08..0x10` | `lease_epoch` | `u64` BE | Lease epoch |
| `0x10..0x18` | `frame_seq` | `u64` BE | Frame sequence number |
| `0x18..0x1A` | `profile_id` | `u16` BE | `0x0014` (`cnsa2-nss`) \| `0x0015` (`eu-nato-hybrid`) |
| `0x1A..0x1C` | `flags` | `u16` BE | Known mask `0x000F` (`FLAG_KNOWN_MASK`) |
| `0x1C..0x20` | `payload_len` | `u32` BE | `0..=65_536` (`AOQ_MAX_PAYLOAD`) |
| `0x20..0x24` | `gleif_elf` | `[u8; 4]` | ISO 20275 `[A-Z0-9]{4}` |
| `0x24..0x30` | `aead_iv` | `[u8; 12]` | AEAD initialization vector |
| `0x30..0x40` | `prefix_tag` | `[u8; 16]` | AES-256-GMAC tag over 176 B AAD |
| `0x40..0x80` | `slab_sha512` | `[u8; 64]` | FIPS 180-4 SHA-512 |
| `0x80..0xA0` | `lease_nonce` | `[u8; 32]` | Lease nonce |
| `0xA0..0xC0` | `label_binding` | `[u8; 32]` | Label binding |

## API Summary

- `AoqPrefix::decode(&[u8]) -> Result<AoqPrefix, WireError>` — pre-allocation bounds check and big-endian decode.
- `AoqPrefix::encode(&self, &mut [u8; 192]) -> Result<(), WireError>` — validates profile, flags, `gleif_elf`, and `payload_len`, then encodes into a caller-supplied 192 B buffer.
- `AoqPrefix::check_alignment(payload_len, pad_len) -> Result<usize, WireError>` — verifies `(payload_len + pad_len) % 64 == 0` and `payload_len <= 65_536`, returning the 64-byte morsel count.
- `WireError`: `Truncated`, `BadMagic`, `BadCalver`, `BadProfile`, `UnknownFlags`, `BadGleifElf`, `PayloadTooLarge`, `BadAlignment`.

## Cross-Repo Convergence

Validated against `chatman-lean-core @ 11c223b` (`71,057`-vector 3-way parity across Lean/Rust/Elixir).
Open convergence plans for shared wire/kernel alignment are tracked in `affidavit`, `cgap`, `planlaw`, and `graphlaw`.

## Constant-Time Disassembly Gate

- `ct_profile_ok`: verified `0/0/0/0/0` on ARM64 `-O3` (`disasm_ct_gate.py`).
- `validate_header_ct`: open disassembly gate check (`PARTIAL_ALIVE`, `ga_eligible = false`).
