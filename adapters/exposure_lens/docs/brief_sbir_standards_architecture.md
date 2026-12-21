# SBIR / Government Evaluator Standards Architecture Sheet

**System:** `adapters/exposure_lens` (Policy & Exposure Evaluation Adapter)
**Document Type:** 1-Page Standards Architecture Summary (Evaluator Briefing)
**Current Posture:** `PHASE0_WORKSTATION` | **`ga_eligible = false`**

---

## 1. Architectural Thesis

`exposure_lens` implements deterministic, fail-closed policy evaluation and auditability by composing established, peer-reviewed open standards instead of proprietary runtime semantics. Each layer isolates a distinct failure class—memory safety, fault containment, data interchange, untrusted execution, declarative policy logic, analytical projection, and cryptographic agility—so independent evaluators can verify each boundary with standard tooling.

## 2. Standards-Based Stack

| Layer | Standard / Technology | Architectural Role | Verification Basis |
| :--- | :--- | :--- | :--- |
| **Systems Core** | **Rust** | Memory-safe compiled execution for parsers, policy kernels, and canonical serialization without garbage-collection pauses. | Ownership/borrow-checker guarantees eliminate common C/C++ memory-corruption classes (use-after-free, buffer over-read). |
| **Concurrency & Fault Isolation** | **Elixir / BEAM (OTP Actor Model)** | Isolated lightweight processes with share-nothing heaps, explicit message passing, and hierarchical supervision trees. | Process crashes remain locally contained and recoverable under deterministic OTP restart strategies. |
| **Data Interchange** | **Apache Arrow** | Standardized columnar in-memory format for zero-copy IPC across analytical, policy, and native stages. | Typed schemas reduce serialization drift and parsing overhead across polyglot boundaries. |
| **Untrusted Execution** | **WebAssembly (Wasm) Sandboxing** | W3C WebAssembly Core execution model providing linear-memory isolation and explicit host-import capability gating. | Guest modules cannot access host memory, filesystem, or network outside explicitly granted host functions. |
| **Semantic Policy Graph** | **W3C RDF / SHACL / N3** | Canonical graph representation (`RDF 1.1`), structural shape validation (`SHACL`), and deterministic rule inference (`Notation3` via `EYE`, `rules/exposure_ifr.n3`) using W3C `ODRL 2.2` and `EARL` vocabularies. | Zero blank nodes and deterministic rule firing produce reproducible `earl:Assertion` pass/fail artifacts. |
| **Deductive Rules** | **Stratified Datalog** | Bottom-up, terminating fixed-point evaluation with stratified negation (`rules/exposure_ifr.dl`). | Decidable polynomial-time evaluation guarantees predictable termination for policy admissibility checks. |
| **Analytical Projection** | **DuckDB / W3C R2RML** | In-process columnar SQL engine (`rules/exposure_ifr.sql`) paired with W3C `R2RML` relational-to-RDF mapping semantics. | Standard relational inspection over materialized views and verifiable correspondence back to RDF graphs. |
| **Cryptographic Agility** | **Dual-Profile PQC Agility (`0.20.2` default)** | Explicit OID-pinned profile selection (`urn:oid:1.3.6.1.4.1.0.20.2` default; `0.20.1` mutually exclusive). Designed for clean algorithm migration under NIST post-quantum standardization. | Enforced by declarative invariants: `0xE824` blocks mixed profiles; `0xE548` blocks `0.20.1` under `PHASE0_WORKSTATION`. |

## 3. Fail-Closed Policy Invariants (Evaluator Reference)

- **`0xE881`** — `DCAT` publication flag must remain `false` for non-public exposure sets.
- **`0xE824`** — Mutual exclusion enforced between crypto profiles `0.20.1` and `0.20.2`.
- **`0xE548`** — Profile `0.20.1` and `ga_eligible = true` are rejected under `PHASE0_WORKSTATION` custody.
- **`0xEA12`** — Active preservation hold prohibits destructive `odrl:delete` permissions.

## 4. Honest Readiness & Custody Disclosure

> **Status:** `PHASE0_WORKSTATION` — **`ga_eligible = false`**

- **Not Production-Accredited (Phase 0):** Current evaluation runs in a workstation development posture (`PHASE0_WORKSTATION`). No operational Authority to Operate (ATO) or General Availability (GA) claim is made.
- **FIPS 140-3 Custody Deferred:** Cryptographic key custody validated to **FIPS 140-3 (CMVP)** is **deferred to an accredited external Hardware Security Module (HSM) at GA**. Phase 0 validates profile-binding, policy enforcement, and agility interfaces only.
- **Independent Assurance Required:** Formal architecture standards reduce specific defect classes and improve auditability, but they do not replace independent security assessments, penetration testing, operational telemetry review, or red-team evaluation prior to deployment.
