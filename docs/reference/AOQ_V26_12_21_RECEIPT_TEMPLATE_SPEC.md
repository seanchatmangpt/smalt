# AoQ v26.12.21 Receipt Template Specification

Status: Active Reference Specification (`PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT`)
Scope: `smalt` (`AoQ v26.12.21`) live receipt templates and verification contracts

## 1. Honest Standing Labels

All live receipts emitted under this specification MUST retain the following honest standing fields until physical 3-AZ Linux `netem`, FIPS 140-3 HSM, `BIS CCATS`, and `11n` evidence exist:

- `ga_eligible = false`
- `crypto_mode = "SHA-512-CHAIN-PHASE0"`
- `extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"`

## 2. TOML Receipt Structure & Seal Separation

Internal configuration and receipts use pure TOML.

- **Live receipt metadata table:** Live receipts carry a `[receipt_meta]` table containing the receipt identifier, UTC timestamp, subject path, full ABI v2 digest, and standing labels.
- **Projected seal table:** A projected seal table is emitted ONLY by the authorized sealing authority after independent verification completes. Live writers and template generators MUST NOT emit, copy, or forge a projected seal table (`ERR_FORGED_PROJECTION_SEAL`).

### 2.1 Minimal Live Receipt Template

```toml
[receipt_meta]
spec = "AOQ_V26_12_21_RECEIPT_TEMPLATE_SPEC"
receipt_id = "aoq-v26-12-21-example"
ga_eligible = false
crypto_mode = "SHA-512-CHAIN-PHASE0"
extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"

[digest]
algorithm = "SHA-512"
subject_sha512 = "sha512:<128 lowercase hex characters>"
```

## 3. Digest Format (ABI v2)

- Every digest field MUST use the `*_sha512` naming convention and carry the `sha512:` prefix followed by exactly 128 lowercase hexadecimal characters (64 raw bytes).
- Truncated 64-hex digests and non-SHA-512 prefixes are rejected fail-closed with `0xE820`.
- Compute digests using `shasum -a 512` only.

## 4. Refusal Code Contract

| Code | Name / Standing | Meaning & Trigger |
| :--- | :--- | :--- |
| `0xE811` | Manifest Check Refusal | `ggen --check` failure on a ggen-projected manifest. Check `0xE811` only on ggen-projected manifests. |
| `0xE607` | `ERR_PCCFV2_768B_CONSERVATION_MISMATCH` | Conservation mismatch detected for the 768-byte PCCFv2 envelope boundary. |
| `0xE820` | Cryptographic Profile / ABI v2 Refusal | Digest or cryptographic profile purity violation, including truncated 64-hex digests, missing `sha512:` prefix, non-SHA-512 digest prefixes, or disallowed algorithms outside the `0x0014` (`cnsa2-nss`) profile. |
| `0xE501` | `UNGROUNDED_FACT` | Claim or receipt entry lacks verified backing on disk or references an unverified artifact. Slot `0xE501` in `rules/graphlaw/refusal_registry.toml` is read-only. |
| `0xE304` | **Unregistered** | Not registered in `rules/graphlaw/refusal_registry.toml`. Must not be emitted or cited as a registered refusal code. |
