# AoQ v26.12.21 Trusted Computing Base (TCB) Boundary

**Document Status:** Phase 1 Specification (`PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT`)
**Scope:** Closed-world Lean 4 formal model `M` for `AoQ v26.12.21` (`crates/aoq-wire/` and `~/smalt`)
**Standing Limits:** `ga_eligible = false`, `crypto_mode = "SHA-512-CHAIN-PHASE0"`, `extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"`, `DCAT = false` (`dcat_enabled = false`)

---

## 1. Purpose

This document defines the exact boundary between what the closed-world Lean 4 model `M` proves and what remains inside the unverified Trusted Computing Base (TCB). Formal proofs inside `M` apply strictly to the abstract state transitions and wire invariants expressed in Lean 4; they do **not** guarantee physical, operational, or end-to-end system safety.

> **Honest Standing Rule:** Never claim total assurance or "100% logical safety". Proofs in `M` are conditional on every assumption and exclusion listed below.

---

## 2. Modeled Scope (`M`)

- Abstract state transitions, frame invariants, and fail-closed refusal conditions expressed in Lean 4 (v4.37.1 absolute toolchain path where pinned).
- Profile purity rules (`0x0014` `cnsa2-nss`): `SHA-512`, `AES-256-GCM/GMAC`, `HKDF-SHA-512`, `ML-KEM-1024`, `ML-DSA-87`, and stateful `RFC 8554 LMS`/`XMSS` (`SP 800-208`) verify-only (`0x02`); excluding stateless `SLH-DSA` (`FIPS 205`), `ML-DSA-65`, `ML-KEM-768`, and non-approved hash algorithms (`0xE820`).
- ABI v2 `*_sha512` digest format: full 64-byte (128 lowercase hex char) `sha512:` prefix only.
- **Public Ontology & `DCAT = false` Invariant:** `DCAT = false` / `dcat_enabled = false`; only public W3C/IEEE ontologies are permitted, with zero private HTTP IRIs.

---

## 2A. Physically Controlled, Air-Gappable Appliance Boundary

- Authoritative TCB commitments stop at **hardware that is physically owned, controlled, and air-gappable (disconnectable)** by the operator.
- Rented or third-party cloud runs operate outside physical ownership and disconnectability guarantees and are **non-binding external comparison demos only** — never evidence of physical TCB confinement or production standing.

---

## 3. Closed-World Exclusions (Unverified TCB)

The following components lie **outside** model `M` and are trusted without formal proof from `M`:

1. **Hardware:** CPU microarchitecture, memory controllers, caches, DMA, clocks, RNG/entropy sources, power/thermal faults, and side-channel leakage (electromagnetic, timing, power).
2. **Operating System & Runtime:** Kernel scheduling, virtual memory, network stack, filesystem durability, syscalls, signal delivery, and Erlang/OTP `29.2.1` (`erts-17.1.4`) / Elixir `1.20.5-otp-29` BEAM VM internals.
3. **Compilers & Build Toolchains:** `rustc`, LLVM, `erlc`, Lean 4 kernel/elaborator (`lean`/`leanchecker`), linker, and host loader.
4. **Cryptographic Libraries (`OpenSSL`/`libcrypto`):** Concrete C/assembly implementations of `SHA-512`, `AES-256-GCM/GMAC`, `HKDF-SHA-512`, `ML-KEM-1024`, `ML-DSA-87`, and TLS key exchange (including `:ssl` configuration overriding default hybrid key exchange on `0x0014` paths).
5. **Translator / Extraction Boundary:** Any manual or future automated correspondence between Lean 4 definitions in `M` and executable Rust (`crates/aoq-wire/`) or Elixir/Erlang (`lib/`) code. Under `PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT`, **no automated extraction** is claimed or active.
6. **Real-World Fault & Mutation Blind Spot (~17% Just et al.):** Empirical mutation-testing literature (Just et al.) shows that roughly **17%** of real-world software faults are uncoupled from synthetic mutants. Consequently, passing mutation suites, property checks, or Red Witness courts cannot eliminate residual uncoupled fault classes in executable code.

---

## 4. Extraction, Ontology & Evidence Standing

- `extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"`: Lean 4 specs serve as normative reference models only; production Rust/Elixir implementations are verified independently via compiler checks, `anti-cheat scan`, and paired Red Witness courts.
- `DCAT = false` (`dcat_enabled = false`): public W3C/IEEE ontologies only; zero private HTTP IRIs.
- `ga_eligible = false`: General Availability requires real 3-AZ Linux `netem` evidence, physical FIPS 140-3 HSM validation, `BIS CCATS`, and `11n` evidence.
- `crypto_mode = "SHA-512-CHAIN-PHASE0"`: Phase 0 hash-chain mode only.
- **Standing Ladder Cross-Link:** Monotonic progression across `PARTIAL_ALIVE -> ALIVE_PHASE0 -> ALIVE -> GA` is governed by [AOQ_V26_12_21_STANDING_LADDER.md](./AOQ_V26_12_21_STANDING_LADDER.md); claims on any rung must satisfy both this TCB boundary and the rung's paired physical/operational evidence gates.

---

## 5. Required Paired Verification Outside `M`

Because `M` is closed-world, every boundary assumption requires independent operational verification outside Lean 4:

- Hermetic `env -i` test execution with pinned toolchains.
- Paired Red Witnesses (exiting non-zero) for every positive gate; zero mocks, zero stubbed signers, zero sleep-based synchronization.
- `shasum -a 512` digests only.
