# SMALT AoQ NATO-Local ARD & PRD (`2026-12-21`)

> **Document ID:** `SMALT-AOQ-NATO-LOCAL-ARD-PRD-2026-12-21`  
> **Standing:** `PARTIAL_ALIVE`  
> **Release Gate:** `ga_eligible = false`  
> **Crypto Mode:** `crypto_mode = "SHA-512-CHAIN-PHASE0"`  
> **Extraction Mode:** `extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"`  
> **Ontology Policy:** `dcat_enabled = false` (`DCAT = false`; public W3C/IEEE ontologies only, zero private HTTP IRIs)  
> **Operational Boundary:** Physically controlled, air-gappable appliance  
> **Runtime Baseline:** Erlang/OTP `29.2.1` (`erts-17.1.4`), Elixir `1.20.5-otp-29`, Lean `v4.37.1`, `shasum -a 512` only

---

## 1. Purpose & Deployment Boundary

This authoritative NATO-Local Architecture Requirements Document (ARD) and Product Requirements Document (PRD) defines the verifiable requirements, architectural invariants, live repository baseline, and explicit exclusions for `smalt` (`AoQ v26.12.21`) operating inside a **physically controlled, air-gappable appliance boundary**.

- **Physical Ownership & Disconnectability:** Availability, integrity, and security commitments apply strictly to hardware physically owned, controlled, and air-gappable (disconnectable) by the operator.
- **Non-Binding External Comparisons:** Any rented or third-party cloud run (e.g., 3-AZ `c8g`/`c8gd` + `tc netem`) is strictly a non-binding external comparison demo — never production SLA proof and never a sole GA gate.
- **Cross-References:** [BENCH_FINISH_ARD_PRD_2026_12_21.md](file:///Users/sac/smalt/docs/reference/BENCH_FINISH_ARD_PRD_2026_12_21.md) · [AOQ_V26_12_21_TCB_BOUNDARY.md](file:///Users/sac/smalt/docs/reference/AOQ_V26_12_21_TCB_BOUNDARY.md) · [AOQ_V26_12_21_STANDING_LADDER.md](file:///Users/sac/smalt/docs/reference/AOQ_V26_12_21_STANDING_LADDER.md) · [SMALT_AOQ_NATO_LOCAL_IFR_RULES.dl](file:///Users/sac/smalt/docs/reference/SMALT_AOQ_NATO_LOCAL_IFR_RULES.dl)

---

## 2. Live Verified State (`2026-12-21 / 2026-12-22`)

| Surface | Verified Head / Anchor | Verified Status |
| :--- | :--- | :--- |
| **`~/smalt`** | `@ bbdde40c` | [lib/smalt/tls.ex](file:///Users/sac/smalt/lib/smalt/tls.ex) `10/10` (`0` blocking); [cli/Cargo.lock](file:///Users/sac/smalt/cli/Cargo.lock) regenerated on `sha2 v0.10.9`. |
| **`~/planlaw`** | `@ f3ea88c` | [crates/planlaw-arrow/src/l1bb.rs](file:///Users/sac/planlaw/crates/planlaw-arrow/src/l1bb.rs) `10/10` (`0` blocking); `cargo test -p planlaw-arrow` `26/26`. |
| **`~/receipts`** | `@ 703ec95` | `RW-09` `KILLED` (`11/12` on `verify_rw01_rw12_matrix.py`); [AOQ_26_12_21_EXPLORE_30_LEDGER.toml](file:///Users/sac/receipts/v26.12.20/AOQ_26_12_21_EXPLORE_30_LEDGER.toml) reconciled. |
| **`/Users/sac/glaw`** | `@ 78497a4` | `ahead = 0` (`origin/main` synchronized). |
| **Host Disk (`/dev/disk3s5`)** | Live host measurement | `120 GiB` free (`87%` used; above `110 GiB` abort floor). |

---

## 3. Product Requirements (`PRD-CTQ-01..08`)

| ID | Critical-to-Quality Requirement | Acceptance Criteria | Live Standing |
| :--- | :--- | :--- | :--- |
| **`PRD-CTQ-01`** | **Pure BEAM Transport Runtime** | `0` `.py` runtime files under `lib/`; pure Elixir/Erlang transport path on OTP `29.2.1` (`erts-17.1.4`) / Elixir `1.20.5-otp-29`. | Verified locally |
| **`PRD-CTQ-02`** | **`AoQ v26.12.21` Wire Purity** | `#![no_std]`, `#![forbid(unsafe_code)]`, zero-dep `crates/aoq-wire/` `192 B` prefix framing, decode fidelity, and `16 MiB` `W-S4` bounds. | `PARTIAL_ALIVE` |
| **`PRD-CTQ-03`** | **Cryptographic Digest Hygiene** | ABI v2 `*_sha512` (full 64-byte / 128 lowercase hex `sha512:` prefix); `cli/Cargo.lock` on `sha2 v0.10.9`; zero banned legacy hash executable code or deps. | `PARTIAL_ALIVE` |
| **`PRD-CTQ-04`** | **`0x0014` (`cnsa2-nss`) Profile Purity** | Permit only `SHA-512`, `AES-256-GCM/GMAC`, `HKDF-SHA-512`, `ML-KEM-1024`, `ML-DSA-87`, and stateful `RFC 8554 LMS`/`XMSS` (`SP 800-208`) verify-only (`0x02`); reject excluded algorithms fail-closed (`0xE820`). | `PARTIAL_ALIVE` |
| **`PRD-CTQ-05`** | **OTP 29.2.1 TLS Key-Exchange Pinning** | Explicitly override `:ssl`'s default hybrid key-exchange group on all `0x0014` TLS paths via [lib/smalt/tls.ex](file:///Users/sac/smalt/lib/smalt/tls.ex) (`supported_groups: [:mlkem1024]`, `versions: [:"tlsv1.3"]`, `signature_algs: [:mldsa87]`, `0xE820` enforcement). | `tls.ex` `10/10` (`0` blocking) |
| **`PRD-CTQ-06`** | **Durable Broker Parity** | Strictly separate unauthenticated UDP loopback benches from authenticated `SASL PLAIN + TCP + acks=-1` broker durability measurements. | `PARTIAL_ALIVE` |
| **`PRD-CTQ-07`** | **Hermetic Red-Witness Verification** | Every positive gate paired with a non-zero-exiting Red Witness inside `env -i`; zero mocks, stubbed signers, or sleep-based synchronization races. | `11/12` `KILLED` (`RW-09` `KILLED`; `RW-07` host-blocked) |
| **`PRD-CTQ-08`** | **Honest Evidence & Receipt Sealing** | Pure TOML live receipts carrying `[receipt_meta]`, `shasum -a 512` digests, reconciled ledger counts, and zero forged `[projection_seal]`. | `PARTIAL_ALIVE` (`EXPLORE_30_LEDGER` reconciled) |

---

## 4. Architectural Invariants (`ARD-INV-01..11`)

Every invariant below is fail-closed; **refusal slot `0xE304` is unregistered in `~/sjira/rules/graphlaw/refusal_registry.toml` and MUST NEVER be registered, emitted, or cited** (enforced in [SMALT_AOQ_NATO_LOCAL_IFR_RULES.dl](file:///Users/sac/smalt/docs/reference/SMALT_AOQ_NATO_LOCAL_IFR_RULES.dl)).

| ID | Architectural Invariant | Enforcement Mechanism |
| :--- | :--- | :--- |
| **`ARD-INV-01`** | Zero banned legacy hash algorithms in executable paths, deps, lockfiles, or templates (`sha2 v0.10.9` / `SHA-512` only). | `Profile.lean` ban rules, `0xE820` negative tests, `aoq_no_blake3_gate.sh`, `cli/Cargo.lock` lock check. |
| **`ARD-INV-02`** | Full 64-byte (128 lowercase hex) `sha512:` ABI v2 digest format everywhere; reject truncated 64-hex and non-`sha512:` prefixes fail-closed (`0xE820`). | ABI v2 codec and verifier boundary checks (`graphlaw` / `ash_graphlaw` / `aoq-wire`). |
| **`ARD-INV-03`** | `0x0014` (`cnsa2-nss`) allow/deny policy and OTP 29 `:ssl` default hybrid key-exchange exclusion enforced fail-closed (`0xE820`); `0xE607` reserved strictly for `768 B` `PccfV2` conservation; **no `0xE304`**. | [lib/smalt/tls.ex](file:///Users/sac/smalt/lib/smalt/tls.ex) `enforce_cnsa2_groups/2`, `0xE820` / `0xE607` Red Witnesses, IFR Datalog rules. |
| **`ARD-INV-04`** | Zero OTP 28 / Elixir `1.19.5` or shadowing `.asdf` shim (`erts-17.1.1`) mixing with OTP `29.2.1` (`erts-17.1.4`) / Elixir `1.20.5-otp-29`. | Explicit toolchain pinning inside hermetic `env -i`. |
| **`ARD-INV-05`** | Single foreground builder/compiler/sealer (`build_ceiling = 1`) paired with disjoint parallel edit-only writer lanes; `P13 -> P11` acyclic wave order. | Coordinator-only foreground builds/tests/commits; disjoint `writes(W, F)` IFR checks. |
| **`ARD-INV-06`** | Zero mocks, stubbed signers, or `Process.sleep` / `:timer.sleep` synchronization races. | `anti-cheat scan` (`bb05dfc`+) and Red Witness non-vacuity checks. |
| **`ARD-INV-07`** | Public W3C/IEEE ontologies only (`dcat_enabled = false`), zero private HTTP IRIs. | `ontology/aoq.ttl` and manifest audit gates. |
| **`ARD-INV-08`** | Pure TOML for internal configs and live receipts (`[receipt_meta]` only; never forge `[projection_seal]`). | TOML parser validation and receipt schema checks. |
| **`ARD-INV-09`** | `/Users/sac/.local/bin/glaw` invoked at pack-admission/compile-time only — never on the per-frame transport hot path. | Architecture boundary and `aoq-wire` / `planlaw-arrow` (`l1bb.rs`) isolation. |
| **`ARD-INV-10`** | Protect pre-existing untracked files, read-only boundaries (`ops/BLOCKED.md`, `0xE501`, `GALL.ttl`, `GENESIS.ttl`, `/Users/sac/fmam`, `lean-pilot/`), and immutable historical receipts. | Explicit `git add <paths>` (never `git add -A`) and protected-path audits. |
| **`ARD-INV-11`** | Honest standing labels (`ga_eligible = false`, `SHA-512-CHAIN-PHASE0`, `PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT`, `dcat_enabled = false`) and explicit `EXCLUDED_NOT_POSSESSED` disclosure until external physical evidence lands. | Gate review, `AOQ_26_12_21_PROD_VAL_RECEIPT.toml`, and `EXPLORE_30_LEDGER` reconciliation. |

---

## 5. `EXCLUDED_NOT_POSSESSED` (Explicit Negative Evidence & Closed-World Limits)

The following evidence classes, runtime artifacts, and assurance claims are **NOT possessed** in the current `PARTIAL_ALIVE` baseline and are **strictly excluded** from all standing claims:

1. **Physical 3-AZ Appliance Fault & Network Evidence:** Real 3-AZ Linux `netem` packet-loss, jitter, reorder, and partition runs inside the physically controlled, air-gappable appliance boundary (`RW-07` remains `PARTIAL_HOST_BLOCKED` on macOS loopback).
2. **Physical FIPS 140-3 Level 3/4 HSM Custody:** Hardware root-of-trust signing and key-custody audits (runtime operates strictly in `crypto_mode = "SHA-512-CHAIN-PHASE0"`).
3. **Export & Regulatory Filings:** `BIS CCATS` export-classification determination and `11n` production-equivalent evidence.
4. **Matched-Auth / Matched-Durability Broker & External Contender Runs:** Full `SASL PLAIN + TCP + acks=-1` production-parity broker evidence and missing local contender builds (`Kafka 4.4.0`, `Redpanda`, `WarpStream`, `Arrow Flight`, `s2n-quic >= 1.93.0`, `msquic`, `avec-arrow 67c0ec1`).
5. **Automated Lean-to-Code Extraction:** Automated correspondence between Lean 4 model `M` and Rust/Elixir executables (`extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"`; `charon-aeneas/pins.lock` empty, `Bridge.lean` absent).
6. **Unverified TCB & Mutation Blind Spots:** Silicon/hardware defects, physical/EM/timing side channels, OS kernel / BEAM VM internals, compiler/toolchain defects (`rustc`, LLVM, `erlc`, Lean 4 kernel), and uncoupled real-world fault classes (~17% mutation blind spot per Just et al.).
7. **Unregistered Refusal Slot `0xE304`:** Absent from `~/sjira/rules/graphlaw/refusal_registry.toml`; forbidden from registration, emission, or citation as a valid refusal code.

---

## 6. Current Verified Commits (`2026-12-21 18:15 PST`)

> **Release Gate:** `ga_eligible = false`

| Surface / Gate | Verified Anchor / Result | Notes |
| :--- | :--- | :--- |
| **`~/smalt`** | `smalt @ c7cbd656` | Verified commit head |
| **`~/planlaw`** | `planlaw @ 304ac38` | Verified commit head |
| **`~/cgap`** | `cgap @ ab6c3b7a` | Verified commit head |
| **`~/graphlaw`** | `graphlaw @ 849f695` | Verified commit head |
| **`~/ash_graphlaw`** | `ash_graphlaw @ eedfdf9` | Verified commit head |
| **`~/affidavit`** | `affidavit @ 5eb47e6` | Verified commit head |
| **`~/receipts`** | `receipts @ cac9697` | Verified commit head |
| **`/Users/sac/glaw`** | `glaw @ 78497a4` | Verified commit head |
| **`C0` (`EmitRust.lean`)** | `10/10` | `C0` `EmitRust.lean` |
| **`spar` Kani** | `0/203` | `spar` Kani (`ga_eligible = false`) |

