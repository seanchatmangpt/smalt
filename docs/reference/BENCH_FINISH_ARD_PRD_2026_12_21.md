# Bench Finish ARD & PRD Reference (`2026-12-21`)

> **Standing:** `PARTIAL_ALIVE`  
> **Release Gate:** `ga_eligible = false`  
> **Crypto Mode:** `crypto_mode = "SHA-512-CHAIN-PHASE0"`  
> **Extraction Mode:** `extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"`  
> **Runtime Baseline:** Erlang/OTP `29.2.1` (`erts-17.1.4`), Elixir `1.20.5-otp-29`

This reference document consolidates the Product Requirements (`PRD-CTQ-01..08`), Architectural Invariants (`ARD-INV-01..11`), traceability matrix, and honest `PARTIAL_ALIVE` standing for the `smalt` bench finish (`AoQ v26.12.21`).

---

## 1. Product Requirements (`PRD-CTQ-01..08`)

| ID | Critical-to-Quality Requirement | Acceptance Criteria | Current Status |
| :--- | :--- | :--- | :--- |
| `PRD-CTQ-01` | Pure BEAM Transport Runtime | Zero `.py` runtime files under `lib/`; pure Elixir/Erlang transport path. | Verified locally |
| `PRD-CTQ-02` | `AoQ v26.12.21` Wire Purity | `#![no_std]` zero-dependency `crates/aoq-wire/` crate framing and decode fidelity. | `PARTIAL_ALIVE` |
| `PRD-CTQ-03` | Cryptographic Digest Hygiene | ABI v2 `*_sha512` (full 128 lowercase hex `sha512:` prefix); zero banned legacy hash executable code or deps. | `PARTIAL_ALIVE` |
| `PRD-CTQ-04` | `0x0014` (`cnsa2-nss`) Profile Purity | Allow `SHA-512`, `AES-256-GCM/GMAC`, `HKDF-SHA-512`, `ML-KEM-1024`, `ML-DSA-87`, stateful `LMS`/`XMSS` verify-only (`0x02`); reject excluded algorithms fail-closed (`0xE820`). | `PARTIAL_ALIVE` |
| `PRD-CTQ-05` | OTP 29.2.1 TLS Key-Exchange Pinning | Explicitly override `:ssl`'s default hybrid key-exchange group on all `0x0014` TLS paths. | Open / requires gate proof |
| `PRD-CTQ-06` | Durable Broker Parity | Separate unauthenticated UDP bench numbers from `SASL PLAIN + TCP + acks=-1` broker measurements. | `PARTIAL_ALIVE` |
| `PRD-CTQ-07` | Hermetic Red-Witness Verification | Every positive gate paired with a non-zero-exiting Red Witness inside `env -i`; zero mocks or sleep races. | `PARTIAL_ALIVE` |
| `PRD-CTQ-08` | Honest Evidence & Receipt Sealing | Pure TOML live receipts with `[receipt_meta]`, `shasum -a 512` digests, and no forged `[projection_seal]`. | `PARTIAL_ALIVE` |

---

## 2. Architectural Invariants (`ARD-INV-01..11`)

| ID | Architectural Invariant | Enforcement Mechanism |
| :--- | :--- | :--- |
| `ARD-INV-01` | Zero banned legacy hash algorithms in executable paths, deps, lockfiles, and templates. | Explicit ban rules (`Profile.lean`, `0xE820` negative tests, repo digest gates). |
| `ARD-INV-02` | Full 64-byte (128 lowercase hex) `sha512:` digest format everywhere; reject truncated 64-hex and non-`sha512:` prefixes fail-closed (`0xE820`). | ABI v2 codec and verifier boundary checks. |
| `ARD-INV-03` | `0x0014` (`cnsa2-nss`) algorithm allow/deny list enforced fail-closed (`0xE820`). | Runtime profile validation and red-witness negative tests. |
| `ARD-INV-04` | No OTP 28 / Elixir `1.19.5` bytecode mixing with OTP `29.2.1` (`erts-17.1.4`) / Elixir `1.20.5-otp-29`. | Pinned toolchain paths inside hermetic `env -i`. |
| `ARD-INV-05` | Single foreground builder/compiler/sealer (`build_ceiling = 1`). | Disjoint parallel edit-only writers; foreground-only build, scan, test, and commit. |
| `ARD-INV-06` | Zero mocks, stubbed signers, or `Process.sleep` / `:timer.sleep` synchronization races. | `anti-cheat scan` and code-review gates. |
| `ARD-INV-07` | Public W3C/IEEE ontologies only (`DCAT = false`), zero private HTTP IRIs. | Ontology/manifest audit gates. |
| `ARD-INV-08` | Pure TOML for internal configs and live receipts (`[receipt_meta]`; never forge `[projection_seal]`). | Receipt template spec and TOML parser checks. |
| `ARD-INV-09` | Graphlaw CLI (`/Users/sac/.local/bin/glaw`) invoked at pack-admission/compile-time only, never per-frame hot path. | Architecture boundary review. |
| `ARD-INV-10` | Protect pre-existing untracked files and immutable historical records (`HFP2_LOOPBACK_BOUNDARY.md:78`, `smalt_byte_for_byte_receipt.json`). | Explicit `git add <paths>` (never `git add -A`). |
| `ARD-INV-11` | Honest standing labels retained until 3-AZ Linux `netem`, physical FIPS 140-3 HSM, `BIS CCATS`, and `11n` evidence exist. | Gate review and receipt metadata validation. |

---

## 3. Traceability Matrix

| PRD CTQ | Mapped ARD Invariants | Verification Surface | Standing |
| :--- | :--- | :--- | :--- |
| `PRD-CTQ-01` | `ARD-INV-04`, `ARD-INV-05` | `lib/` runtime file audit + OTP 29.2.1 build | `ALIVE` (local) |
| `PRD-CTQ-02` | `ARD-INV-05`, `ARD-INV-06`, `ARD-INV-09` | `crates/aoq-wire/` `#![no_std]` checks | `PARTIAL_ALIVE` |
| `PRD-CTQ-03` | `ARD-INV-01`, `ARD-INV-02` | `0xE820` tests + `anti-cheat scan` | `PARTIAL_ALIVE` |
| `PRD-CTQ-04` | `ARD-INV-01`, `ARD-INV-03` | `0x0014` profile allow/deny matrix | `PARTIAL_ALIVE` |
| `PRD-CTQ-05` | `ARD-INV-03`, `ARD-INV-04` | `:ssl` key-exchange override check on OTP 29.2.1 | `OPEN` |
| `PRD-CTQ-06` | `ARD-INV-06`, `ARD-INV-11` | UDP vs `SASL PLAIN + TCP + acks=-1` separation | `PARTIAL_ALIVE` |
| `PRD-CTQ-07` | `ARD-INV-05`, `ARD-INV-06` | Paired Red Witness in hermetic `env -i` | `PARTIAL_ALIVE` |
| `PRD-CTQ-08` | `ARD-INV-07`, `ARD-INV-08`, `ARD-INV-10`, `ARD-INV-11` | TOML `[receipt_meta]` + `shasum -a 512` | `PARTIAL_ALIVE` |

---

## 4. Honest `PARTIAL_ALIVE` Standing

`smalt` is honestly recorded as **`PARTIAL_ALIVE`** (`ga_eligible = false`). The following evidence classes do **not** yet exist and must not be claimed or inferred from local loopback runs:

1. **3-AZ Linux `netem`** fault-injection and latency soak evidence.
2. **Physical FIPS 140-3 HSM** signing and key-custody evidence (current mode remains `SHA-512-CHAIN-PHASE0`).
3. **`BIS CCATS`** export-classification determination.
4. **`11n`** production-equivalent durability and broker parity evidence (unauthenticated UDP benches are never conflated with `SASL PLAIN + TCP + acks=-1`).
5. **Automated extraction** (current mode remains `PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT`).

All future updates to this document must preserve explicit `file://` evidence links and matching `env -i` Red Witness exit codes before advancing any row from `PARTIAL_ALIVE` or `OPEN`.
