# AoQ v26.12.21 — DMEDI Matrix, Named Graphs & Conformance Levels

> **Status:** Reference specification for `AoQ v26.12.21` (`~/smalt`)
> **Date:** 2026-12-21
> **Digest Policy:** `SHA-512` only (full 128 lowercase hex chars, `sha512:` prefix)
> **Standing Labels:** `ga_eligible = false`, `crypto_mode = "SHA-512-CHAIN-PHASE0"`, `extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"`

This document defines the 5-phase **DMEDI** (Define, Measure, Explore, Develop, Implement)
verification matrix (`RW-01..RW-12`), the 6 named RDF graphs (`G_TBOX..G_QUARANTINE`), the
3 machine conformance levels, and exact alignment with the authoritative refusal registry
at `~/sjira/rules/graphlaw/refusal_registry.toml`.

---

## 1. Five-Phase DMEDI Matrix (`RW-01..RW-12`)

Every positive claim requires a paired **Red Witness** (`RW-01..RW-12`) that exits non-zero
inside a hermetic `env -i` environment when the invariant is violated.

| Phase | ID | Invariant / Gate | Red Witness Condition (Must Exit Non-Zero) | Refusal Code |
| --- | --- | --- | --- | --- |
| **Define** | `RW-01` | Refusal registry slot integrity | Any spec/code cites an unregistered code or mutates `0xE501` (`UNGROUNDED_FACT`) | `0xE501` |
| **Define** | `RW-02` | `0x0014` (`cnsa2-nss`) profile purity | Presence of banned non-`SHA-512` hashes, `SLH-DSA`, `ML-DSA-65`, `ML-KEM-768`, or hybrid TLS default | `0xE820` |
| **Measure** | `RW-03` | ABI v2 `*_sha512` digest shape | Non-`sha512:` prefix, uppercase hex, or truncated 64-hex digest instead of 128-hex `sha512:` | `0xE820` |
| **Measure** | `RW-04` | Conservation of 768B PCCFv2 envelope | Byte-length or conservation mismatch on PCCFv2 768-byte frame | `0xE607` |
| **Measure** | `RW-05` | Metrology & `initcwnd=10` flight budget | Payload exceeds `14,600 B` (IPv4) / `14,280 B` (IPv6+ts) or violates `N_iid` sample floor | `0xE210` |
| **Explore** | `RW-06` | Ontology & IRI isolation | Private HTTP IRI, `DCAT = true`, or unapproved non-public ontology term in `G_TBOX` | `0xE501` |
| **Explore** | `RW-07` | Named-graph separation | Direct write from `G_QUARANTINE` into `G_ABOX` or `G_RECEIPTS` without court admission | `0xE501` |
| **Develop** | `RW-08` | `#![no_std]` zero-dep `aoq-wire` build | External crate dep, `std` leak, or non-deterministic codec path in `crates/aoq-wire/` | `0xE820` |
| **Develop** | `RW-09` | OTP `29.2.1` + Elixir `1.20.5-otp-29` pin | Shadowing shim (`erts-17.1.1`) or OTP 28 bytecode mixed into OTP 29 runtime | `0xE820` |
| **Develop** | `RW-10` | Zero mocks / zero sleeps discipline | `Process.sleep` / `:timer.sleep` race, stubbed signer, or disabled TLS/SASL/durability | `0xE501` |
| **Implement** | `RW-11` | Receipt chain & `[receipt_meta]` seal | Missing `sha512:` chain link, forged `[projection_seal]`, or invalid TOML schema | `0xE820` |
| **Implement** | `RW-12` | Honest standing & GA gate lock | Claiming `ga_eligible = true` or production readiness without 3-AZ `netem`, HSM, `BIS CCATS`, `11n` | `0xE501` |

> **Scope note:** Unauthenticated UDP loopback benchmarks do **not** satisfy `RW-10` or
> `RW-12` for `SASL PLAIN + TCP + acks=-1` broker durability claims.

---

## 2. Six Named Graphs (`G_TBOX..G_QUARANTINE`)

| # | Named Graph | Purpose | Mutability | Allowed Writers |
| --- | --- | --- | --- | --- |
| 1 | `G_TBOX` | Public W3C/IEEE ontology vocabulary and class/property axioms (`DCAT = false`, zero private HTTP IRIs) | Versioned / read-only at runtime | Schema release seal only |
| 2 | `G_SHAPES` | SHACL constraint shapes and structural guards enforced by `glaw` | Versioned / read-only at runtime | Schema release seal only |
| 3 | `G_ABOX` | Admitted operational instance assertions that have passed `G_SHAPES` and `G_RULES` | Append / versioned via admission | Court-verified admission pipeline |
| 4 | `G_RULES` | Declarative SPARQL/N3 rule packs and refusal-mapping laws (`glaw` pack-admission/compile-time only) | Versioned / read-only at runtime | Rule-pack seal only |
| 5 | `G_RECEIPTS` | Immutable `SHA-512` chained TOML/RDF receipt ledger (`[receipt_meta]` only; never forged `[projection_seal]`) | Append-only | Receipt sealer (single foreground writer) |
| 6 | `G_QUARANTINE` | Unverified, rejected, or tainted inputs isolated fail-closed prior to adjudication | Write-once per incident | Guard / refusal boundary only |

### Promotion Flow

```text
External Input -> G_QUARANTINE --(SHACL + Rule Court + SHA-512 Seal)--> G_ABOX -> G_RECEIPTS
                      |
                      +--(fail-closed refusal: 0xE607 / 0xE820 / 0xE501)--> remain quarantined
```

No edge permits direct promotion from `G_QUARANTINE` to `G_ABOX` or `G_RECEIPTS` without
passing `G_SHAPES` and `G_RULES` verification.

---

## 3. Three Machine Conformance Levels

| Level | Name | Required Artifacts & Checks | Standing Ceiling |
| --- | --- | --- | --- |
| **L1** | **Spec & Wire Conformant** | `AoQ v26.12.21` `#![no_std]` `aoq-wire` spec, `G_TBOX`/`G_SHAPES` public ontology purity, `RW-01..RW-04` and `RW-06..RW-09` passing in `env -i` | `ga_eligible = false` (spec/local only) |
| **L2** | **Single-Host Runtime Conformant** | L1 plus OTP `29.2.1` (`erts-17.1.4`) + Elixir `1.20.5-otp-29` pinned, `RW-05`, `RW-10`, `RW-11` passing, `anti-cheat scan` clean, `SHA-512` receipt chain verified on loopback | `ga_eligible = false` (no 3-AZ / HSM) |
| **L3** | **Production / GA Conformant** | L2 plus real 3-AZ Linux `netem` fault receipts, `SASL PLAIN + TCP + acks=-1` broker proof, physical **FIPS 140-3 HSM**, `BIS CCATS` export classification, `11n` evidence, and `RW-12` clearance | Eligible for Board GA review |

Current repository standing is **L1 (spec & local tooling)** transitioning toward **L2**;
**L3** remains blocked by external network, hardware-security, and regulatory evidence.

---

## 4. Refusal Registry Alignment

Authoritative source: `~/sjira/rules/graphlaw/refusal_registry.toml` (185 registered codes).
Do **not** restate or mutate registry senses outside the authoritative file.

| Code | Registry Status | Canonical Name / Meaning | Alignment Note |
| --- | --- | --- | --- |
| `0xE607` | Registered | `ERR_PCCFV2_768B_CONSERVATION_MISMATCH` | Enforced by `RW-04` on 768-byte PCCFv2 envelope conservation. |
| `0xE820` | Registered | Crypto / profile / ABI v2 digest purity refusal | Enforced by `RW-02`, `RW-03`, `RW-08`, `RW-09`, `RW-11` (rejects banned non-`SHA-512` hashes, truncated digests, excluded PQC algorithms, and `0x0014` violations). |
| `0xE501` | Registered (**Protected Read-Only**) | `UNGROUNDED_FACT` | Slot `0xE501` is immutable. Never repurpose or mutate. Enforced by `RW-01`, `RW-06`, `RW-07`, `RW-10`, `RW-12`. |
| `0xE304` | **UNREGISTERED** | *Not present in `refusal_registry.toml`* | **Do not emit or cite as a registered refusal code.** Any path requiring a refusal in the `0xE3xx` band must first be formally registered in `~/sjira/rules/graphlaw/refusal_registry.toml`; until then, fail closed via an existing registered code (e.g., `0xE501` or `0xE820`). |

---

## Cross-References

- [`AOQ_V26_12_21_BOARD_GO_NOGO.md`](file:///Users/sac/smalt/docs/reference/AOQ_V26_12_21_BOARD_GO_NOGO.md)
- [`AOQ_V26_12_21_METROLOGY_NOTES.md`](file:///Users/sac/smalt/docs/reference/AOQ_V26_12_21_METROLOGY_NOTES.md)
- [`AOQ_V26_12_21_RECEIPT_TEMPLATE_SPEC.md`](file:///Users/sac/smalt/docs/reference/AOQ_V26_12_21_RECEIPT_TEMPLATE_SPEC.md)
- [`AOQ_V26_12_21_3AZ_CLOUD_PLAN.md`](file:///Users/sac/smalt/docs/reference/AOQ_V26_12_21_3AZ_CLOUD_PLAN.md)
