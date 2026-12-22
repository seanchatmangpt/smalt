# AoQ v26.12.21 — 3-AZ Cloud Non-Binding Comparison Demo Plan (`c8g`/`c8gd` + `tc netem`)

> **Standing:** `ga_eligible = false` · `crypto_mode = "SHA-512-CHAIN-PHASE0"` · `extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"` · `DCAT = false`  
> **Classification:** **Non-binding external comparison demo** (side-by-side bake-off against competing tools) on rented AWS hardware — **NOT** production SLA proof and **NOT** a binding guarantee.  
> **Target Deployment Boundary:** Production / authoritative operation targets a **physically controlled, air-gappable appliance boundary**, not shared/rented public cloud hardware.  
> **Scope:** Non-binding multi-AZ Linux comparison demo harness for `~/smalt` (`AoQ v26.12.21`, pure Elixir/Erlang transport + `#![no_std]` zero-dep `crates/aoq-wire/`).  
> **Runtime Baseline:** Erlang/OTP `29.2.1` (`erts-17.1.4`), Elixir `1.20.5-otp-29`, ABI v2 `*_sha512` (128 lowercase hex chars, `sha512:` prefix).

---

## 1. Purpose, Demo Framing & Appliance Boundary

This document defines a **strictly non-binding external comparison demo** (a repeatable bake-off against competing transport/messaging tools) using AWS Graviton4 `c8g`/`c8gd` instances with Linux `tc netem` impairment. Results from rented cloud VMs are **not** production SLA proof, **not** a binding reliability or availability guarantee, and **not** a substitute for qualification on owned hardware.

- **Physically Controlled, Air-Gappable Appliance Boundary:** Authoritative `AoQ v26.12.21` deployments reside inside a physically controlled, air-gappable appliance boundary (operator-controlled hardware, deterministic local keying, zero public-cloud custody assumptions). Rented 3-AZ AWS instances exist solely so external evaluators can compare `~/smalt` against competing tools on familiar commodity infrastructure.
- **No Shortcuts on Wire/Crypto Semantics:** Loopback benches and unauthenticated UDP probes do **not** reflect multi-AZ or broker behavior. Even in a comparison demo, this plan preserves the observation obligations (`O1..O7`), witness suites (`W-S1..W-S5`), and `Decimal(prec=80)` i.i.d. sample budgets (`N_iid`), while keeping `ga_eligible = false`, `crypto_mode = "SHA-512-CHAIN-PHASE0"`, `extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"`, and `DCAT = false`.

---

## 2. 3-AZ `c8g` / `c8gd` + `tc netem` Matrix

| Axis | Configuration |
| :--- | :--- |
| **Topology** | 3 distinct Availability Zones (`az-a`, `az-b`, `az-c`), minimum 1 leader + 2 followers per quorum cell. |
| **Compute** | AWS Graviton4 `c8g` (network/compute-bound transport) and `c8gd` (local NVMe durability & fsync-path testing). |
| **OS / Kernel** | Linux (pinned kernel; `tc` / `sch_netem` enabled). |
| **Impairment (`tc netem`)** | Baseline (0 ms, 0% loss); symmetric jitter/delay; asymmetric inter-AZ RTT; bounded packet loss; temporary AZ-level blackhole / partition & heal. |
| **Broker / Wire Contract** | Do not conflate unauthenticated UDP benches with `SASL PLAIN + TCP + acks=-1` brokers. Any `0x0014` (`cnsa2-nss`) TLS path must override OTP 29 `:ssl`'s default hybrid key exchange. |
| **Disk Guard** | Abort multi-GB soak writes if target volume drops below `110 GiB` free. |

---

## 3. Observation Obligations (`O1..O7`)

- **O1 — Wire & ABI v2 Integrity:** Verify full 64-byte (`128` lowercase hex char) `sha512:` digests across all `*_sha512` fields; fail-closed (`0xE820`) on non-`sha512:` prefixes or truncated 64-hex digests.
- **O2 — Multi-AZ Latency & Tail Distribution:** Capture end-to-end RTT, p50/p95/p99/p99.9 under clean and `tc netem` profiles.
- **O3 — Partition, Drop, & Heal Conservation:** Verify zero silent drops or duplicate commits across asymmetric inter-AZ partitions and heals.
- **O4 — Durability & fsync Path (`c8gd`):** Verify write-ahead / commit acknowledgment strictly after durable flush on local NVMe (`c8gd`), with zero disabled durability shortcuts.
- **O5 — Crypto Profile Purity (`0x0014`):** Confirm `SHA-512`, `AES-256-GCM/GMAC`, `HKDF-SHA-512`, `ML-KEM-1024`, `ML-DSA-87`, and stateful `RFC 8554 LMS`/`XMSS` (`SP 800-208`) verify-only (`0x02`). Reject excluded non-`0x0014` suites (`0xE820`).
- **O6 — OTP 29.2.1 / `aoq-wire` Parity:** Verify identical frame framing and refusal behavior between Elixir `1.20.5-otp-29` (`erts-17.1.4`) and `#![no_std]` `crates/aoq-wire/`.
- **O7 — Hermetic Receipt Sealing:** Emit pure TOML receipts with `[receipt_meta]` and `shasum -a 512` digests (never forge `[projection_seal]`).

---

## 4. Witness Suites (`W-S1..W-S5`)

Every positive check requires a paired **Red Witness** exiting non-zero inside hermetic `env -i`. Zero mocks, zero stubbed signers, zero `Process.sleep` / `:timer.sleep` races.

| Witness | Target | Red Witness Requirement |
| :--- | :--- | :--- |
| **W-S1** | ABI v2 `*_sha512` & digest validation | Inject truncated 64-hex or non-`sha512:` digest prefix; assert non-zero fail-closed refusal (`0xE820`). |
| **W-S2** | `tc netem` packet loss / reorder / jitter | Exceed loss/corruption threshold or inject forged frame; assert non-zero refusal / no silent accept. |
| **W-S3** | 3-AZ quorum partition & heal | Partition minority AZ; assert minority refuses committed write acknowledgment. |
| **W-S4** | `0x0014` TLS / cipher policy | Present any excluded hybrid/legacy key exchange or non-`0x0014` signature profile; assert handshake/policy rejection (`0xE820`). |
| **W-S5** | Durability & receipt verification (`c8gd`) | Tamper receipt TOML or drop fsync invariant; assert non-zero verification exit. |

---

## 5. `Decimal(prec=80)` `N_iid` Sample Budgets

Under the zero-failure rule at confidence $1 - \alpha = 0.95$ ($\alpha = 0.05$) for failure rate $p = 10^{-k}$ computed with `Decimal(prec=80)`:

$$N_{\text{iid}} = \left\lceil \frac{\ln(0.05)}{\ln(1 - 10^{-k})} \right\rceil$$

| Target Class | Failure Rate ($p$) | `N_iid` (0 failures @ 95% CI) |
| :--- | :--- | ---: |
| **4n** | $10^{-4}$ | `29,956` |
| **5n** | $10^{-5}$ | `299,572` |
| **6n** | $10^{-6}$ | `2,995,731` |
| **8n** | $10^{-8}$ | `299,573,226` |

> **Honest Limit:** This 3-AZ AWS `c8g`/`c8gd` + `tc netem` plan is a **non-binding external comparison demo** only — not production SLA proof, not a binding guarantee on rented cloud hardware, and not a replacement for the physically controlled, air-gappable appliance boundary. `11n` evidence, physical FIPS 140-3 HSM attestation, `BIS CCATS`, and real 3-AZ Linux `tc netem` execution are **not** yet present. Standing remains `ga_eligible = false`, `crypto_mode = "SHA-512-CHAIN-PHASE0"`, `extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"`, and `DCAT = false`.
