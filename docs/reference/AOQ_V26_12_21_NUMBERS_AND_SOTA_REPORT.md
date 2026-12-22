# Smalt / AoQ v26.12.21 — Complete Numbers, Context & SOTA Report

**Document ID:** `AOQ-V26-12-21-NUMBERS-SOTA`  
**Anchor Timestamp:** `2026-12-21T16:27:00-08:00` (Monday, PST)  
**Standing:** **`PARTIAL_ALIVE`** · `ga_eligible = false` · `crypto_mode = "SHA-512-CHAIN-PHASE0"` · `extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"` · `dcat_enabled = false`  
**Concurrency Model:** `build_ceiling = 1` (parallel edit-only writers across disjoint files + one foreground builder/compiler/sealer)  
**Host:** Apple M3 Max (`arm64`), 16 physical cores, `48.00 GiB` RAM (`51,539,607,552 B`), `4.00 MiB` L2 (`4,194,304 B`), `128 B` cacheline, macOS `27.2.1` (`26B131`), `/dev/disk3s5` = `121 GiB` free (`87%` used)

---

## 1. Executive Summary

Across `~/smalt`, `~/receipts`, `~/graphlaw`, `~/ash_graphlaw`, `~/affidavit`, `~/cgap`, and `~/planlaw`, local engineering verification on `v26.12.21` established **unquantized single-core wire codec floors (`9.458 ns` encode, `9.875 ns` decode, `2.708 ns` refusal, zero allocations)**, **exact `Decimal(prec=80)` statistical floors (`8n = 299,573,226`)**, **40/40 Lean 4 proofs (`v4.37.1`, `anti-cheat 10/10`)**, and **fail-closed `SHA-512` ABI v2 gates**.

**What this does NOT prove:** Single-host M3 Max loopback numbers do **not** prove general availability (`GA`), multi-zone cloud resilience, physical FIPS 140-3 Level 3/4 HSM custody, `CT-KAT`/Microwalk constant-time clearance, or matched-auth/matched-durability head-to-head broker wins.

---

## 2. Verified Live Repository State (`ahead = 0`)

| Repository | HEAD | ahead | Key Status |
|---|---|---:|---|
| `~/smalt` | `e68853fe` | `0` | `aoq-wire` `9/10` (`0` blocking), `lib/smalt/aoq` `9/10` (`0` blocking, `42` files), `tls.ex` `9/10` (`7` blocking — open), `verify_bench_finish_local.sh` PASS |
| `~/receipts` | `45daab9` | `0` | `AOQ_26_12_21_PROD_VAL_RECEIPT.toml`, `AOQ_26_12_21_BYTE_FOR_BYTE_SEAL.toml`, `AOQ_26_12_21_DMEDI_SEAL.toml`, `AOQ_26_12_21_BENCH_FINISH_RECEIPT.toml`, `AOQ_26_12_21_REGULATORY_CLOCKS.toml` (`7/7` clocks verified) |
| `~/graphlaw` | `80f46b4` | `0` | `gac:*Sha512` + `P13_SIDECAR_CUTOVER_PLAN.md` (`ops/BLOCKED.md` untouched) |
| `~/ash_graphlaw` | `64c2262` | `0` | `SHA-512` ABI v2 bridges + `P11_REGEN_CHECKLIST.md` |
| `~/affidavit` | `bce5397` | `0` | `crates/affidavit-wire/README.md` (`192 B` `AOQ_PREFIX_LEN` shared constant) |
| `~/cgap` | `7d631f8a` | `0` | `crates/cgap-aoq/README.md` (transitive dependency order documented) |
| `~/planlaw` | `4d05924` | `0` | `crates/planlaw-arrow/README.md` (`align(128)` `RingSlot` & `thread_local! RefCell` arenas) |
| `~/ggen-marketplace` | `da8729fb6` | `0` | `boundary-pack` & `crate-pack` migrated to `sha2::Sha512` |
| `~/rust-lean` | `58dbc79` | `0` | Stale `praxis-lean-axiom-gate` doc ref renamed |
| `~/praxis-graphlaw` | `deca928` | `0` | Comment-only dead `~/praxis` path removed |
| `/Users/sac/glaw` | configured | — | `origin https://github.com/seanchatmangpt/glaw.git` verified |

---

## 3. Core Wire Codec Performance (`MEASURED_NOW`)

### A. Unquantized Batched `--release` (`K = 1,000`, `24 MHz` counter → `0.0417 ns/op` effective quantum)
Source: `crates/aoq-wire/tests/aoq_wire_batched_bench.rs` (`200` sample batches, `20` warmup batches, zero allocations, `#![no_std]`, `#![forbid(unsafe_code)]`, zero deps).

| Operation | `min` | `p50` | `p95` | `p99` | `mean` | Single-Core Floor @ `p50` |
|---|---:|---:|---:|---:|---:|---:|
| **`encode`** | `7.958 ns` | **`9.458 ns`** | `9.666 ns` | **`9.709 ns`** | `9.216 ns` | `105.73M ops/s` (`20.30 GB/s` of 192 B prefix) |
| **`decode`** | `9.791 ns` | **`9.875 ns`** | `10.083 ns` | **`10.209 ns`** | `9.892 ns` | `101.27M ops/s` (`19.44 GB/s` of 192 B prefix) |
| **`validation_refusal`** | `2.666 ns` | **`2.708 ns`** | `2.709 ns` | **`3.334 ns`** | `2.712 ns` | `369.28M ops/s` (`70.90 GB/s` of 192 B prefix) |

- **Tick-alignment verification:** Every percentile lands within `±0.02` ticks of an exact integer `24 MHz` counter tick (`191–233` encode, `235–245` decode, `64–80` refusal).
- **Skew observation:** `encode` shows `mean = 9.216 ns < p50 = 9.458 ns` (`-0.242 ns`), consistent with a bimodal warm fast-path vs. cold/preempted samples.
- **Comparison context:** Prior single-op quantized `--release` read `41 ns` p50 / `42 ns` p99 (capped by the `41.67 ns` tick floor). Debug test profile read `333 ns` encode / `208 ns` decode / `42 ns` refusal.
- **Scope caveat:** Strictly in-memory `192 B` prefix codec floors — excludes sockets, `AES-256-GMAC` verification, TLS 1.3 handshake, and disk durability.

### B. Fuzz & Structural Tests (`MEASURED_NOW`)
- `aoq_wire_fuzz.rs`: `1,200,000` PRNG frames + exhaustive boundary vectors — **PASS** (`0.86 s` debug).
- `aoq_wire_red_witness_exit.rs`: **6/6 PASS** (exhaustive 1-bit flips on magic, calver, profile_id, reserved flags, payload_len, gleif_elf).
- `byte_for_byte_parity.rs`: **3/3 PASS** (`385 B` `aoq_26_12_21_golden.hex`, `0x0014`/`0x0015`, `W-S4` `256 × 65,536`).
- `slot256_alignment.rs`: **PASS** (`192 % 64 = 0`, `192 % 128 = 64`, `256 % 128 = 0`, `768 % 128 = 0`).
- `pccf_768_conservation.rs`: **2/2 PASS** (`704 + 64 = 768`, `4,800 % 64 = 0`, `4,800 % 128 = 64`).
- `golden_cross_repo_contract.rs`: **3/3 PASS** (`385 B` accepted, `131 B` `aoq_v3_golden.hex` rejected as truncated).
- `kingman_rho_contract.rs`: **2/2 PASS** (`0.50 → 1.0`, `0.80 → 4.0`, `0.95 → 19.0`, `0.99 → 99.0`, `1.0` panics).
- `ws4_framing_limits.rs`: **1/1 PASS** (`16,777,216 B` payload + `49,344 B` header overhead).

---

## 4. `SHA-512` Merkle + `ML-DSA-87` Amortization (`MEASURED_NOW` / Supplied Anchor)

Source: `~/receipts/v26.12.20/canonical/bench_merkle_pqc2.py` (`0xE607`, `6/6` Red Witnesses killed).  
Single ops: `merkle_leaf(768B)` `p50 = 1.125 µs` · `pccf_v2_env_verify(704B)` `p50 = 1.416 µs` · `ml_dsa_87_sign_p50_anchor = 245.9 µs` *(supplied anchor, not measured live on-host)*.

| Batch `N` | Payload | Build `p50` | Leaf/s | Batch + 1 Sig | Unbatched | Amort/Leaf | Speedup | Verify `p50` | Detached Proof (`SHA-512`) |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `10` | `7,680 B` | `18.375 µs` | `544,218` | `264.275 µs` | `2,470.250 µs` | `26.427 µs` | `9.347×` | `9.083 µs` | `256 B` (`4 × 64 B`) |
| `64` | `49,152 B` | `109.417 µs` | `584,918` | `355.317 µs` | `15,809.600 µs` | `5.552 µs` | `44.494×` | `9.083 µs` | `384 B` (`6 × 64 B`) |
| `128` | `98,304 B` | — | — | — | — | — | — | — | `448 B` (`7 × 64 B`) |
| `256` | `196,608 B` | `430.959 µs` | `594,024` | `676.859 µs` | `63,238.400 µs` | `2.644 µs` | `93.429×` | `9.166 µs` | `512 B` (`8 × 64 B`) |
| `1,024` | `786,432 B` | `1,723.583 µs` | `594,111` | `1,969.483 µs` | `252,953.600 µs` | `1.923 µs` | `128.44×` *(sign-only anchor ratio `127.87×`)* | `9.292 µs` | `640 B` (`10 × 64 B`) |

*(Note: `128.44×` (`128.4365×`) is `unbatched_leaf_plus_sign / batched_total` (`1,024 × (1.125 + 245.9) / 1,969.483` = `252,953.600 / 1,969.483`); `127.87×` (`245.9 / 1.923`) is `sign_only_anchor / amort_total_per_leaf` (dropping the `1.125 µs` `merkle_leaf(768B)` term from the numerator), not a rounding artifact of `128.44×`.)*

---

## 5. Historical On-Disk BEAM Benchmarks (`HISTORICAL_ON_DISK`)

### `aq_boundary_alloc.jsonl` (`2026-12-21`, `gc_count_delta = 0`)
| Op | Payload | `alloc_words/op` | Bytes/op (64-bit BEAM) | `reds/op` | Verdict |
|---|---:|---:|---:|---:|---|
| `frame_encode` | `1 / 256 / 4,080 B` | `9.001` | `72.0 B/op` | `12.0` | `PASS` |
| `frame_split` | `1 / 256 / 4,080 B` | `24.001–26.001` | `192.0–208.0 B/op` | `12.0` | `PASS` *(above `128 B/op` fence)* |
| `cursor` | `1 / 256 / 4,080 B` | `0.001` | `~0 B/op` | `16.0` | `PASS` |
| `pterm_read` | `1 / 256 / 4,080 B` | `3.001` | `24.0 B/op` | `9.0` | `PASS` |

### `kafka-vs-aoq.jsonl` (`2026-11-05`, pre-`F2` — **NOT apples-to-apples**)
- `kaf_acked_min` (`SASL PLAIN + TCP + acks=-1`): `47.91 ops/s` (`20.87 ms/op`), `5.34 B/op` (`PASS`)
- `kaf_ff` (send-only TCP): `100,492.03 ops/s` (`INFO_unfenced_pairing_row`)
- `aoq_drain_min` (unauthenticated UDP + `atomics:get`): `84,177.85 ops/s`, **`904.18 B/op`** (`7.06×` over `128 B/op` ceiling, `RED:alloc_disclosed_honest_fail`)
- Ratio `1,757.04×` is disclosed as non-comparable ack-vs-drain asymmetry (`Crime D3`).

---

## 6. Wire Geometry, `initcwnd=10`, Cachelines & Queue Bounds (`MODELED_LOWER_BOUND`)

- **Cacheline Geometry:**
  - `AoQ v26.12.21` prefix: `192 B` (`192 % 64 = 0`, `192 % 128 = 64` → use `256 B` padded slot on ARM64).
  - `PccfV2`: `768 B` (`704 B + 64 B`, `12 × 64 B` x86, `6 × 128 B` ARM64).
  - `AOD2`: `4,800 B` (`75 × 64 B` x86, `37.5 × 128 B` ARM64).
- **`initcwnd=10` (`14,600 B`) Cold TLS `1.3` (`0x0014`) Handshake:**
  - Leaf-only (`ML-KEM-1024` ct `1,568 B` + `ML-DSA-87` pk `2,592 B` + leaf sig `4,627 B` + CV sig `4,627 B`): **`13,414 B`** (`1,186 B` headroom, `91.88%` → `1 RTT`).
  - With `1` intermediate CA (`+7,219 B`): **`20,633 B`** (`+6,033 B` / `+41.32%` → `2 RTT`).
  - TLS `1.3` wire cipher recorded honestly as `TLS_AES_256_GCM_SHA384` beside `envelope_digest = "SHA-512"`.
- **Kingman `rho / (1 - rho)`:** `0.50 → 1.00×` · **`0.80` (`0xE210`) → `4.00×`** · `0.90 → 9.00×` · `0.95 → 19.00×` · `0.99 → 99.00×`.

---

## 7. Exact Statistical Sample Floors (`Decimal(prec=80)`) & Regulatory Clocks

| Nines | `C = 0.95` Exact `N_iid` | `C = 0.99` Exact `N_iid` | `N_eff` (`Kish DEFF = 5.95`, `m=100, ρ=0.05`) |
|---:|---:|---:|---:|
| `3n` | `2,995` | `4,603` | — |
| `4n` | `29,956` | `46,050` | `178,239` |
| `5n` | `299,572` | `460,515` | `1,782,454` |
| `6n` | `2,995,731` | `4,605,168` | `17,824,600` |
| `7n` | `29,957,322` | `46,051,700` | — |
| **`8n`** | **`299,573,226`** *(float64 trap: `299,573,225`)* | `460,517,017` | **`1,782,460,695`** |
| `9n` | `2,995,732,273` | `4,605,170,184` | — |
| `11n` | `299,573,227,354` | `460,517,018,597` | — |

**7 Canonical Regulatory Dates (anchored to `2026-12-21`):**  
`eu_cra_art_14`: `2026-09-11` (`-101 d`) · `eo_14412_s6c_far_pqc_proposed`: `2026-12-19` (`-2 d`) · **`cnsa_2_0_nss_new_acquisitions`: `2027-01-01` (`+11 d`)** · `cisa_cbom_far_vdp`: `2027-03-19` (`+88 d`) · `eu_cra_annex_1_full`: `2027-12-11` (`+355 d`) · `cnsa_2_0_phase_out`: `2030-12-31` (`+1,471 d`) · `cnsa_2_0_full_mandate`: `2031-12-31` (`+1,836 d`).

---

## 8. 3-AZ AWS Cloud Proof Estimate (`MODELED_FROM_PUBLIC_RATE`, `us-east-1`, Dec 2026)

- `c8g.4xlarge`: **`$0.63808/hr`** · `c8gd.4xlarge`: **`$0.7838/hr`**
- **4-node** (`3 c8gd + 1 c8g`): **`$2.9895/hr`** (`$11.96` / 4h)
- **6-node** (`3 c8gd + 3 c8g`): **`$4.2656/hr`** (`$17.06` / 4h · **`$34.13` / 8h** · `$102.38` / 24h)
- **`EXCLUSIONS`:** cross-AZ egress, EBS/IOPS, NAT/VPC endpoints, physical FIPS 140-3 HSM custody, `BIS CCATS`, and customer-specific `0x0404` `OCEL 2.0` traces (`CUSTOM_QUOTE_REQUIRED` / `0xE409`).

---

## 9. SOTA Context & Honest External Blockers

- **Formal TCB Boundary:** Lean 4 `v4.37.1` proves `40/40` theorems inside closed-world model `M` under `[propext, Classical.choice, Quot.sound]` (`anti-cheat 10/10`, `0` findings). Hardware, OS, compilers, OpenSSL/libcrypto, translator (`PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT`, empty `charon-aeneas/pins.lock`, no `Bridge.lean`), and ~17% uncoupled real-fault blind spots (Just et al. FSE 2014) lie outside the TCB. Never write "100% logical safety".
- **Remaining Local Items:** `tls.ex` `7` blocking `anti-cheat` findings, post-`F2` `kafka_vs_aoq_court.erl` execution (`BURN_IN=30000`), `100k` cross-repo diff fuzz raw JSON, `smalt/cli/Cargo.lock` regen, and `~/graphlaw` `P13` → `~/ash_graphlaw` `P11` cutover.
- **External GA Blockers (`ga_eligible = false`):** 3-AZ Linux `c8gd`/`c8g` + `tc netem` matched-auth/durability runs against unmodified contenders (`Kafka 4.4.0`, `Redpanda`, `WarpStream`, `Arrow Flight`, `s2n-quic >= 1.93.0`), `F_FULLFSYNC` / `O_DIRECT + FUA` syscall traces, physical FIPS 140-3 L3/4 HSM custody, linked-binary `CT-KAT`/Microwalk (`RW-09`), `BIS CCATS`, `avec-arrow 67c0ec1`, and `8n–11n` tail runs with measured `lag-1 ρ`.
