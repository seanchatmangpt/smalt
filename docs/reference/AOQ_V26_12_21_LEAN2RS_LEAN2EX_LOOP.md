# AoQ v26.12.21 — Unified `chatman-lean-core` (`e3bfb9f`) `lean2rs` + `lean2ex` Loop & `C1` Target

> **Status:** `PARTIAL_ALIVE` (`C0` baseline verified; `C1` convergence target)
> **Release Gate:** `ga_eligible = false`
> **Crypto Mode:** `crypto_mode = "SHA-512-CHAIN-PHASE0"`
> **Extraction Mode:** `extraction_mode = "LEAN_EMIT_PHASE0_NO_TRANS_VALIDATOR"` (crate emitter: `LEAN_EMIT_NO_STD_PHASE0_NO_TRANS_VALIDATOR`; AoQ release posture: `PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT`)
> **Ontology Policy:** `dcat_enabled = false` (`DCAT = false`; public W3C/IEEE ontologies only, zero private HTTP IRIs)
> **Upstream Anchor:** `seanchatmangpt/chatman-lean-core` @ `e3bfb9f` ([`/Users/sac/chatman-lean-core`](file:///Users/sac/chatman-lean-core/README.md))
> **Lean Toolchain:** `leanprover/lean4:v4.37.1` ([lean-toolchain](file:///Users/sac/chatman-lean-core/lean-toolchain), `autoImplicit = false`, `relaxedAutoImplicit = false`)
> **Receipt Anchor:** [LEAN2RS_LEAN2EX_C0_RECEIPT.toml](file:///Users/sac/receipts/v26.12.20/LEAN2RS_LEAN2EX_C0_RECEIPT.toml) · [C0_LEAN_EMIT_RUST_RECEIPT.toml](file:///Users/sac/receipts/v26.12.20/C0_LEAN_EMIT_RUST_RECEIPT.toml)

---

## 1. Purpose & Honest Standing

This reference summarizes the unified `chatman-lean-core` (`e3bfb9f`) forward-emission loop targeting `#![no_std]` Rust (`lean2rs`) and 64-bit-masked pure Elixir (`lean2ex`), its `47`-job Lean 4 build, `8/8` Red Witnesses killed, the first-class `crates/` and `lib/` layout rule, and the downstream **`C1`** convergence target for `smalt` (`AoQ v26.12.21`).

### Disclosed Limits (No Self-Certification)

- **No automated translation validation:** `lean2rs`, `lean2ex`, and `ChatmanCore.EmitRust` are Phase-0 direct emitters from restricted Lean definitions/IR (`LeanEmitIR`). No mechanized translation-validation proof links `ChatmanCore/*` Lean theorems to emitted Rust or Elixir ASTs.
- **Constant-time caveat:** Emitted Rust `Mask64` operations are **not** certified constant-time (CT) until compiled target disassembly passes `check_ring0_ct_disasm.sh`.
- **Target semantic delta (`coldRestart`):** In `lean2rs` (`watermark_cold_restart`), `ChatmanCore.Watermark.coldRestart` uses `wrapping_add(1)` on `u64` `epoch` at `u64::MAX`, whereas `lean2ex` (`cold_restart/1`) and `ChatmanCore.EmitRust` (`cold_restart`) check overflow and fail closed with `{:error, :epoch_overflow}` / `Err(AdmitError::EpochOverflow)`.
- **Separation of verifier from controller:** Enforced by `ChatmanCore.Lattice.PromotionWitness` (`verifier ≠ controller`, `not_self_verified` in [Lattice.lean](file:///Users/sac/chatman-lean-core/ChatmanCore/Lattice.lean)) and externally graded under `0xE605` (`anti-cheat`, `leanchecker`, and [axiom_audit.py](file:///Users/sac/spar/verify/lean-bridge/py/axiom_audit.py)); see [TCB_AND_LEAN2EX_BOUNDARY.md](file:///Users/sac/chatman-lean-core/docs/TCB_AND_LEAN2EX_BOUNDARY.md).

---

## 2. Unified `lean2rs` + `lean2ex` Loop (`e3bfb9f`)

```text
ChatmanCore (8 pure Lean 4 v4.37.1 modules)
  │
  ▼
LeanEmitIR (total, fail-closed IR: 6 IRTypes, 7 IROps, validateModule/validateFunc)
  ├──► lean2rs ──► #![no_std] #![forbid(unsafe_code)] Rust   (first-class crates/)
  └──► lean2ex ──► pure Elixir + Bitwise.band(..., 0xFFFFFFFFFFFFFFFF) (first-class lib/)
         │
         ├──► scripts/verify_lean2_emitters.sh (47-job lake build + SHA-512 idempotency + 8/8 RWs)
         ├──► tests/parity_check.py            (Python 3.13 exact u64 ≡ Rust ≡ Elixir + 0xE811 TOML seal)
         └──► /Users/sac/lean2ex              (read-only reverse oracle Elixir -> Lean; 0xEB01..0xEB05)
```

### 2.1 Specification Core & Total IR

- **`ChatmanCore` (8 modules, [ChatmanCore.lean](file:///Users/sac/chatman-lean-core/ChatmanCore.lean)):** `Audit`, `BitVec`, `Bounds`, `CheckedArith`, `Mask64`, `Watermark`, `Lattice`, and `Cli`.
- **`LeanEmitIR` ([LeanEmitIR/IR.lean](file:///Users/sac/chatman-lean-core/LeanEmitIR/IR.lean)):**
  - **Permitted `IRType`:** `u64`, `mask64`, `bool`, `watermark`, `optU64`, `optWatermark`.
  - **Supported `IROp` (7 primitives with `expectedSignature` proofs):** `u64AddChecked`, `maskAnd`, `maskOr`, `maskNot`, `watermarkLt`, `watermarkAdmit`, `watermarkColdRestart`.
  - **Fail-closed validator (`validateModule` / `validateFunc`):** Rejects empty names/modules, duplicate declarations, `isTotal = false`, `isSafe = false`, signature mismatches, and forbidden tokens (`Nat`, `Int`, `String`, `List`, `Array`, `Float`, `IO`, `Fin`, `partial`, `unsafe`, `axiom`, `sorry`).

### 2.2 Dual Forward Emitters

| Emitter | Lean Sources | Output Contract | Fail-Closed Guards |
| :--- | :--- | :--- | :--- |
| **`lean2rs`** | [Lean2Rs.lean](file:///Users/sac/chatman-lean-core/lean2rs/Lean2Rs.lean), [Lean2RsMain.lean](file:///Users/sac/chatman-lean-core/lean2rs/Lean2RsMain.lean) | `#![no_std]`, `#![forbid(unsafe_code)]`, `// TRACE: <Decl> LEAN_EMIT_PHASE0_NO_TRANS_VALIDATOR`; emits `u64_add_checked`, `Mask64`, `mask_and/or/not`, `Watermark`, `watermark_lt`, `watermark_admit`, `watermark_cold_restart`. | Rejects forbidden Lean tokens (`Nat`..`sorry`, `admit`) and Rust heap/panic patterns (`.unwrap(`, `.expect(`, `panic!(`, `Vec<`, `String`, `Box<`, `alloc::`, `std::`). |
| **`lean2ex`** | [Lean2Ex.lean](file:///Users/sac/chatman-lean-core/lean2ex/Lean2Ex.lean), [Lean2ExMain.lean](file:///Users/sac/chatman-lean-core/lean2ex/Lean2ExMain.lean) | Pure zero-dep `ChatmanCoreGen` with `@spec`, `# TRACE: <Decl> LEAN_EMIT_PHASE0_NO_TRANS_VALIDATOR`, and `Bitwise.band(..., 0xFFFFFFFFFFFFFFFF)` (`u64MaskHex`) wrapping to prevent BEAM arbitrary-precision integer drift. | Rejects forbidden Lean tokens and BEAM effects (`GenServer`, `Process.sleep`, `:timer.sleep`, `System.cmd`, `Port`, `:socket`, `File.`, `:ets`, `:dets`, `send(`, `receive`, `spawn`); verifies `# TRACE:`, `@spec `, and `0xFFFFFFFFFFFFFFFF`. |

- **Reverse Oracle Boundary (`/Users/sac/lean2ex`):** [lean2ex/README.md](file:///Users/sac/lean2ex/README.md) provides the read-only reverse arrow (`Elixir pure subset -> Lean 4 v4.37.1`, `0xEB01..0xEB05`, `PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT`). `chatman-lean-core` never imports or depends on `lean2ex`.

---

## 3. `47`-Job Build, Idempotency & `8/8` Red Witnesses Killed

Recorded in [LEAN2RS_LEAN2EX_C0_RECEIPT.toml](file:///Users/sac/receipts/v26.12.20/LEAN2RS_LEAN2EX_C0_RECEIPT.toml) and verified by [verify_lean2_emitters.sh](file:///Users/sac/chatman-lean-core/scripts/verify_lean2_emitters.sh):

1. **`47`-Job Lean 4 Build (`lake_jobs = 47`):**
   - Pinned `/Users/sac/.elan/toolchains/leanprover--lean4---v4.37.1/bin/lake build ChatmanCore LeanEmitIR lean2rs lean2ex` builds all 4 libraries (`ChatmanCore`, `LeanEmitIR`, `Lean2Rs`, `Lean2Ex`) and both executables (`lean2rs`, `lean2ex`) defined in [lakefile.toml](file:///Users/sac/chatman-lean-core/lakefile.toml).
2. **Byte-for-Byte `SHA-512` Idempotency (`lean2rs_idempotent = true`, `lean2ex_idempotent = true`):**
   - Both `lean2rs --out-rs` and `lean2ex --out-ex` emit deterministic output across consecutive runs with matching `shasum -a 512` digests.
3. **`8/8` Red Witnesses Killed (`red_witnesses_killed = 8`):**
   - All 4 forbidden inputs (`Nat`, `String`, `Fin`, `sorry`) are rejected fail-closed with exit code `1` on **both** emitters (`4/4` `lean2rs --check-bad <kind>` + `4/4` `lean2ex --check-bad <kind>` = `8/8` killed):
     - `lean2rs` emits `rejected bad input (<kind>)` and `forbidden Lean token rejected: <kind>`.
     - `lean2ex` emits `rejected bad kind '<kind>'` and `forbiddenType` / `forbiddenConstruct "<kind>"` (verifying zero `internal error` or `unknownBadKind` fallback).

---

## 4. First-Class `crates/` and `lib/` Layout (No `generated/` Folder)

Per [chatman-lean-core/README.md](file:///Users/sac/chatman-lean-core/README.md), emitted artifacts must live in **first-class `crates/`** (for `#![no_std]` Rust) and **first-class `lib/`** (for pure Elixir) — **never** under a `generated/` directory:

| Target Language | Required First-Class Root | Current Artifacts on Disk | Legacy Transitional `generated/` Debt |
| :--- | :--- | :--- | :--- |
| **Rust (`#![no_std]`)** | `crates/` | [`chatman-lean-core/crates/chatman_core_gen/`](file:///Users/sac/chatman-lean-core/crates/chatman_core_gen/Cargo.toml) (`bounds.rs`, `mask64.rs`, `watermark.rs` via [emit_c0.lean](file:///Users/sac/chatman-lean-core/scripts/emit_c0.lean)); [`smalt/crates/aoq-wire/`](file:///Users/sac/smalt/crates/aoq-wire/Cargo.toml) | [`lean2rs/generated/chatman_core_gen/src/lib.rs`](file:///Users/sac/chatman-lean-core/lean2rs/generated/chatman_core_gen/src/lib.rs) (to be retired into first-class `crates/`). |
| **Elixir (pure BEAM)** | `lib/` | [`chatman-lean-core/lib/chatman_core_gen/`](file:///Users/sac/chatman-lean-core/lib/chatman_core_gen/mix.exs) (`mix.exs` + [`chatman_core_gen_test.exs`](file:///Users/sac/chatman-lean-core/lib/chatman_core_gen/test/chatman_core_gen_test.exs)); [`smalt/lib/smalt/aoq/`](file:///Users/sac/smalt/lib/smalt/aoq/wire_26_12_21.ex) | [`lean2ex/generated/chatman_core_gen/lib/chatman_core_gen.ex`](file:///Users/sac/chatman-lean-core/lean2ex/generated/chatman_core_gen/lib/chatman_core_gen.ex) (to be migrated to `lib/chatman_core_gen/lib/chatman_core_gen.ex`). |

> **Layout migration note:** [verify_lean2_emitters.sh](file:///Users/sac/chatman-lean-core/scripts/verify_lean2_emitters.sh) currently compares against `lean2rs/generated/...` and `lean2ex/generated/...` on disk; retiring those transitional `generated/` paths into first-class `crates/` and `lib/` is part of converging the target layout.

---

## 5. `C0` Baseline vs. `C1` Convergence Target

| Milestone | Scope & Artifacts | Verification Anchor | Standing |
| :--- | :--- | :--- | :--- |
| **`C0` (Landed Baseline)** | Core scalar/mask/watermark primitives (`u64_add_checked`, `Mask64`, `Watermark`): `ChatmanCore.EmitRust` (`crates/chatman_core_gen/src/{bounds,mask64,watermark}.rs`) + unified `lean2rs`/`lean2ex` loop (`e3bfb9f`). | `47`-job `lake build`, `8/8` RWs killed, `anti_cheat_score = "10/10"` (`0` blocking). | `PARTIAL_ALIVE` (`ga_eligible = false`) |
| **`C1` (Target Next Step)** | Wire- & transport-level convergence in `~/smalt`: eliminate Rust (`crates/aoq-wire/`) vs. Elixir (`lib/smalt/aoq/wire_26_12_21.ex`) decode/validation drift (`profile_id`, `flags` mask, `payload_len <= 65_536`, `gleif_elf` `[A-Z0-9]{4}` — `238/10,000` `P09` disagreements reported in [AOQ_26_12_21_PROD_VAL_RECEIPT.toml](file:///Users/sac/receipts/v26.12.20/AOQ_26_12_21_PROD_VAL_RECEIPT.toml)); land emitted Rust/Elixir modules cleanly in first-class `crates/` and `lib/` (zero `generated/` dirs) with paired Red Witnesses (`0xE820`, `0xE607`, `0xE811`) and 3-way parity in `env -i` on OTP `29.2.1` (`erts-17.1.4`) / Elixir `1.20.5-otp-29`. | Target: `0` Rust/Elixir differential fuzz disagreements, `anti-cheat scan` clean, `shasum -a 512` TOML seals verified, `P13 -> P11` order preserved. | **Target (Not Yet Sealed)** (`ga_eligible = false`) |

### Cross-References

- [AOQ_V26_12_21_CONVERGENCE_CHECKLIST.md](file:///Users/sac/smalt/docs/reference/AOQ_V26_12_21_CONVERGENCE_CHECKLIST.md)
- [AOQ_V26_12_21_STANDING_LADDER.md](file:///Users/sac/smalt/docs/reference/AOQ_V26_12_21_STANDING_LADDER.md)
- [AOQ_V26_12_21_TCB_BOUNDARY.md](file:///Users/sac/smalt/docs/reference/AOQ_V26_12_21_TCB_BOUNDARY.md)
- [SMALT_AOQ_NATO_LOCAL_ARD_PRD_2026_12_21.md](file:///Users/sac/smalt/docs/reference/SMALT_AOQ_NATO_LOCAL_ARD_PRD_2026_12_21.md)
