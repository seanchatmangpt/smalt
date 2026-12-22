# AoQ v26.12.21 — Board-Level Go / No-Go Briefing

> **Status:** Decision-ready briefing for `AoQ v26.12.21` (`~/smalt`)
> **Date:** 2026-12-21
> **Digest Policy:** `SHA-512` only (full 128 lowercase hex chars, `sha512:` prefix)

---

## Executive Recommendation

| Track | Decision | Summary |
| --- | --- | --- |
| **Customer GA Release** | **NO-GO** | Required multi-AZ fault, hardware-security, export-classification, and legal/compliance evidence does not yet exist. |
| **Bounded 3-AZ Cloud Proof Run** | **CONDITIONAL GO** | Authorize an isolated, time-boxed **`~$34 / 8h` (compute-only)** 3-AZ Linux `netem` proof run to close the first real-network evidence gap. |

---

## Standing Labels (Honest Disclosure)

These standing labels remain **locked** until real external evidence is collected and verified:

```toml
ga_eligible = false
crypto_mode = "SHA-512-CHAIN-PHASE0"
extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"
```

Do **not** claim production readiness, FIPS validation, or general availability while any
of these labels hold. Do **not** conflate unauthenticated UDP loopback benchmarks with
`SASL PLAIN + TCP + acks=-1` broker durability.

---

## Honest Scope Limits

1. **Network & Fault Realism:** Current transport evidence is local loopback / single-host
   only. No real 3-AZ Linux `netem` packet-loss, reorder, jitter, or partition runs have
   been executed yet.
2. **Broker & Durability Semantics:** Unauthenticated UDP throughput tests do not represent
   `SASL PLAIN + TCP + acks=-1` broker durability or TLS handshake overhead.
3. **Cryptography & Hardware Root of Trust:** Runtime currently operates in
   `SHA-512-CHAIN-PHASE0`. No physical **FIPS 140-3 HSM** has been integrated or audited.
   (`0x0014` / `cnsa2-nss` profile purity requires `SHA-512`, `AES-256-GCM/GMAC`,
   `HKDF-SHA-512`, `ML-KEM-1024`, `ML-DSA-87`, and verify-only stateful `RFC 8554 LMS`/`XMSS`;
   OTP 29 `:ssl` default hybrid key exchange must be explicitly overridden on any `0x0014` TLS path.)
4. **Export & Regulatory Gating:** No **`BIS CCATS`** classification or **`11n`** evidence
   exists on file.
5. **Extraction Boundary:** `extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"` —
   no automated extraction is authorized in this release.
6. **Cost Estimate Scope:** The **`~$34 / 8h`** figure for the 3-AZ cloud proof run is
   **compute-only**. It excludes cross-AZ data egress, storage, observability, HSM lease,
   legal/export filing, and engineering labor.
7. **Statistical & Queueing Floors:** As documented in
   [`AOQ_V26_12_21_METROLOGY_NOTES.md`](file:///Users/sac/smalt/docs/reference/AOQ_V26_12_21_METROLOGY_NOTES.md),
   `initcwnd=10` flight budgets (`14,600 B` IPv4 standard / `14,280 B` IPv6+timestamps),
   Kingman `0xE210` utilization guard (`rho_max = 0.80`), and exact `N_iid` sample floors
   (`29,956` for `10⁻⁴`, `2,995,731` for `10⁻⁶` at 95% confidence) must be respected before
   making tail-latency or error-rate claims.

---

## GA Readiness Evidence Matrix

| Gate | Required Evidence | Current Status | Blocks GA? |
| --- | --- | --- | :---: |
| **Multi-AZ Network Faults** | 3-AZ Linux `netem` runs with verified receipts | Missing | **Yes** |
| **Hardware Security** | Physical FIPS 140-3 HSM integration & attestation | Missing | **Yes** |
| **Export Control** | `BIS CCATS` classification | Missing | **Yes** |
| **Regulatory / Legal** | `11n` evidence on file | Missing | **Yes** |
| **Broker Durability** | `SASL PLAIN + TCP + acks=-1` end-to-end proof | Not proven by UDP benches | **Yes** |
| **Wire & Metrology Spec** | `AoQ v26.12.21` `#![no_std]` wire + metrology notes | Documented | No (spec only) |

---

## Bounded 3-AZ Cloud Proof Run (`~$34 / 8h` Compute-Only)

**Purpose:** Replace single-host assumptions with reproducible 3-AZ Linux `netem` fault and
tail-latency measurements while keeping spend and blast radius strictly bounded.

- **Budget Cap:** **`~$34`** for an **`8-hour`** compute-only window (no auto-renewal).
- **Workload Scope:** Synthetic test payloads only; zero customer data, zero production
  credentials, zero external egress beyond test teardown.
- **Required Artifacts:** Full `SHA-512` (`shasum -a 512`) receipts covering exact kernel,
  OTP `29.2.1` (`erts-17.1.4`), Elixir `1.20.5-otp-29`, `netem` profiles, and `0xE210`
  (`rho_max = 0.80`) saturation behavior.
- **Stop Conditions:** Hard teardown at 8 hours or immediately if compute spend approaches
  the cap, `/dev/disk` headroom drops below safe thresholds, or any Red Witness fails.
- **Post-Run Posture:** Even if all 3-AZ proof metrics pass, `ga_eligible` remains **`false`**
  until physical FIPS 140-3 HSM, `BIS CCATS`, `11n`, and `SASL PLAIN + TCP + acks=-1` gates
  are independently closed.

---

## Three Board Decisions Requested

### Decision 1 — Customer GA Gate (**Recommend: NO-GO**)
- **Question:** Shall the Board approve customer GA for `AoQ v26.12.21`?
- **Recommendation:** **NO-GO.** Keep `ga_eligible = false`,
  `crypto_mode = "SHA-512-CHAIN-PHASE0"`, and
  `extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"`.
- **Re-entry Condition:** Re-submit only when 3-AZ Linux `netem`, physical FIPS 140-3 HSM,
  `BIS CCATS`, `11n`, and `SASL PLAIN + TCP + acks=-1` evidence are sealed and verified.

### Decision 2 — Bounded 3-AZ Cloud Proof Run (**Recommend: CONDITIONAL GO**)
- **Question:** Shall the Board authorize the time-boxed 3-AZ Linux `netem` proof run?
- **Recommendation:** **CONDITIONAL GO** capped at **`~$34 / 8h` compute-only** (plus
  separate explicit budget approval for any cross-AZ egress), synthetic data only, hard
  auto-teardown, and full `SHA-512` receipt sealing.
- **Condition:** Pre-flight verification confirms OTP `29.2.1` + Elixir `1.20.5-otp-29`
  toolchain pinning and explicit `0x0014` TLS key-exchange override if TLS is exercised.

### Decision 3 — Hardware & Regulatory Long-Lead Authorization (**Recommend: APPROVE SCOPING**)
- **Question:** Shall the Board fund scoping for the three non-software GA blockers?
- **Recommendation:** **Approve scoping & quotes** (without committing GA dates) for:
  1. Physical **FIPS 140-3 HSM** procurement/lease and test-lab integration,
  2. **`BIS CCATS`** export-control filing preparation, and
  3. **`11n`** evidence collection.
- **Rationale:** These three tracks have external lead times that cannot be compressed once
  the 3-AZ cloud proof run completes.
