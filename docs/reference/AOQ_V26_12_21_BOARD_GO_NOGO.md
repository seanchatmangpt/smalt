# AoQ v26.12.21 — Board-Level Go / No-Go Briefing

> **Status:** Decision-ready briefing for `AoQ v26.12.21` (`~/smalt`)
> **Date:** 2026-12-21
> **Deployment Boundary:** Physically controlled, air-gappable appliance
> **Digest Policy:** `SHA-512` only (full 128 lowercase hex chars, `sha512:` prefix)

---

## Executive Recommendation & Operational Boundary

`smalt/aoq` is positioned strictly as a **physically controlled, air-gappable appliance**.
Availability, security, and integrity commitments **stop at hardware you physically own and
can disconnect from the network**.

| Track | Decision | Summary |
| --- | --- | --- |
| **Customer GA Release** | **NO-GO** | Required physical-appliance fault, hardware-security, export-classification, and legal/compliance evidence does not yet exist. |
| **3-AZ AWS `c8g`/`c8gd` + `tc netem` Run** | **CONDITIONAL GO (Non-Binding Demo)** | Authorize an isolated, time-boxed **`~$34 / 8h` (compute-only)** **non-binding external comparison demo** — never production SLA proof and never a sole GA gate. |

---

## Standing Labels (Honest Disclosure)

These standing labels remain **locked** until real external evidence is collected and verified:

```toml
ga_eligible = false
standing = "PARTIAL_ALIVE"
crypto_mode = "SHA-512-CHAIN-PHASE0"
extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"
DCAT = false
```

Do **not** claim production readiness, FIPS validation, or general availability while any
of these labels hold. Do **not** conflate unauthenticated UDP loopback benchmarks with
`SASL PLAIN + TCP + acks=-1` broker durability.

---

## Honest Scope Limits

1. **Physical Appliance Boundary & Uncovered Fault Classes:** `smalt/aoq` commitments stop at
   hardware you physically own and can disconnect from the network (air-gappable appliance).
   Even on physically controlled, air-gapped hardware, proofs do **not** cover physical
   silicon defects, compiler bugs, or untested real-world faults.
2. **Network & Fault Realism:** Current transport evidence is local loopback / single-host
   only. No real 3-AZ Linux `netem` packet-loss, reorder, jitter, or partition runs have
   been executed yet. Any 3-AZ AWS `c8g`/`c8gd` + `tc netem` run is strictly a
   **non-binding external comparison demo** — never production SLA proof and never a sole GA gate.
3. **Broker & Durability Semantics:** Unauthenticated UDP throughput tests do not represent
   `SASL PLAIN + TCP + acks=-1` broker durability or TLS handshake overhead.
4. **Cryptography & Hardware Root of Trust:** Runtime currently operates in
   `SHA-512-CHAIN-PHASE0`. No physical **FIPS 140-3 HSM** has been integrated or audited.
   (`0x0014` / `cnsa2-nss` profile purity requires `SHA-512`, `AES-256-GCM/GMAC`,
   `HKDF-SHA-512`, `ML-KEM-1024`, `ML-DSA-87`, and verify-only stateful `RFC 8554 LMS`/`XMSS`;
   OTP 29 `:ssl` default hybrid key exchange must be explicitly overridden on any `0x0014` TLS path.)
5. **Export & Regulatory Gating:** No **`BIS CCATS`** classification or **`11n`** evidence
   exists on file.
6. **Extraction & Ontology Boundary:** `extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"`
   and `DCAT = false` — no automated extraction is authorized in this release, and only
   public W3C/IEEE ontologies apply.
7. **Cost Estimate Scope:** The **`~$34 / 8h`** figure for the 3-AZ AWS `c8g`/`c8gd` + `tc netem`
   external comparison demo is **compute-only**. It excludes cross-AZ data egress, storage,
   observability, HSM lease, legal/export filing, and engineering labor.
8. **Statistical & Queueing Floors:** As documented in
   [`AOQ_V26_12_21_METROLOGY_NOTES.md`](file:///Users/sac/smalt/docs/reference/AOQ_V26_12_21_METROLOGY_NOTES.md),
   `initcwnd=10` flight budgets (`14,600 B` IPv4 standard / `14,280 B` IPv6+timestamps),
   Kingman `0xE210` utilization guard (`rho_max = 0.80`), and exact `N_iid` sample floors
   (`29,956` for `10⁻⁴`, `2,995,731` for `10⁻⁶` at 95% confidence) must be respected before
   making tail-latency or error-rate claims.

---

## GA Readiness Evidence Matrix

| Gate | Required Evidence | Current Status | Blocks GA? |
| --- | --- | --- | :---: |
| **Physical Appliance & Multi-Node Faults** | Physically controlled appliance fault verification + external `tc netem` comparison receipts (demo only, non-sole gate) | Missing | **Yes** |
| **Hardware Security** | Physical FIPS 140-3 HSM integration & attestation | Missing | **Yes** |
| **Export Control** | `BIS CCATS` classification | Missing | **Yes** |
| **Regulatory / Legal** | `11n` evidence on file | Missing | **Yes** |
| **Broker Durability** | `SASL PLAIN + TCP + acks=-1` end-to-end proof | Not proven by UDP benches | **Yes** |
| **Wire & Metrology Spec** | `AoQ v26.12.21` `#![no_std]` wire + metrology notes | Documented | No (spec only) |

---

## Non-Binding External Comparison Demo: 3-AZ AWS `c8g`/`c8gd` + `tc netem` (`~$34 / 8h` Compute-Only)

**Purpose:** Run a reproducible **non-binding external comparison demo** on 3-AZ AWS
`c8g`/`c8gd` instances with `tc netem` to observe synthetic fault and tail-latency behavior
outside local loopback while keeping spend and blast radius strictly bounded. This run is
**never production SLA proof and never a sole GA gate**; `smalt/aoq` operational commitments
remain bounded to physically owned, air-gappable appliance hardware.

- **Budget Cap:** **`~$34`** for an **`8-hour`** compute-only window (no auto-renewal).
- **Workload Scope:** Synthetic test payloads only; zero customer data, zero production
  credentials, zero external egress beyond test teardown.
- **Required Artifacts:** Full `SHA-512` (`shasum -a 512`) receipts covering exact kernel,
  OTP `29.2.1` (`erts-17.1.4`), Elixir `1.20.5-otp-29`, `c8g`/`c8gd` instance specs,
  `tc netem` profiles, and `0xE210` (`rho_max = 0.80`) saturation behavior.
- **Stop Conditions:** Hard teardown at 8 hours or immediately if compute spend approaches
  the cap, `/dev/disk` headroom drops below safe thresholds, or any Red Witness fails.
- **Post-Run Posture:** Even if all comparison demo metrics pass, `ga_eligible` remains **`false`**
  and `standing` remains **`"PARTIAL_ALIVE"`**. The demo cannot substitute for physical
  appliance verification, physical FIPS 140-3 HSM, `BIS CCATS`, `11n`, or
  `SASL PLAIN + TCP + acks=-1` gates.

---

## Three Board Decisions Requested

### Decision 1 — Customer GA Gate (**Recommend: NO-GO**)
- **Question:** Shall the Board approve customer GA for `AoQ v26.12.21`?
- **Recommendation:** **NO-GO.** Keep `ga_eligible = false`,
  `standing = "PARTIAL_ALIVE"`, `crypto_mode = "SHA-512-CHAIN-PHASE0"`,
  `extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"`, and `DCAT = false`.
- **Re-entry Condition:** Re-submit only when physical-appliance verification, physical
  FIPS 140-3 HSM, `BIS CCATS`, `11n`, and `SASL PLAIN + TCP + acks=-1` evidence are sealed
  and verified (with any 3-AZ AWS `c8g`/`c8gd` + `tc netem` run treated strictly as
  non-binding comparison context, never as a sole GA gate).

### Decision 2 — Non-Binding External Comparison Demo: 3-AZ AWS `c8g`/`c8gd` + `tc netem` (**Recommend: CONDITIONAL GO**)
- **Question:** Shall the Board authorize the time-boxed 3-AZ AWS `c8g`/`c8gd` + `tc netem`
  non-binding external comparison demo?
- **Recommendation:** **CONDITIONAL GO** capped at **`~$34 / 8h` compute-only** (plus
  separate explicit budget approval for any cross-AZ egress), synthetic data only, hard
  auto-teardown, and full `SHA-512` receipt sealing — explicitly scoped as a **non-binding
  external comparison demo** (never production SLA proof and never a sole GA gate).
- **Condition:** Pre-flight verification confirms OTP `29.2.1` + Elixir `1.20.5-otp-29`
  toolchain pinning and explicit `0x0014` TLS key-exchange override if TLS is exercised.

### Decision 3 — Hardware & Regulatory Long-Lead Authorization (**Recommend: APPROVE SCOPING**)
- **Question:** Shall the Board fund scoping for the three non-software GA blockers?
- **Recommendation:** **Approve scoping & quotes** (without committing GA dates) for:
  1. Physical **FIPS 140-3 HSM** procurement/lease and test-lab integration (for physically
     controlled, air-gappable appliance hardware),
  2. **`BIS CCATS`** export-control filing preparation, and
  3. **`11n`** evidence collection.
- **Rationale:** These three tracks have external lead times that cannot be compressed once
  the external comparison demo completes.
