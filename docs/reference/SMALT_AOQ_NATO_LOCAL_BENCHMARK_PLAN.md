# Smalt AoQ NATO-Local Benchmark & Metrology Plan (`v26.12.21`)

> **Standing:** `PARTIAL_ALIVE` · `ga_eligible = false` · `crypto_mode = "SHA-512-CHAIN-PHASE0"` · `extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"` · `dcat_enabled = false`  
> **Scope:** Local Apple M3 Max (`arm64`) NATO-local (`0x0014` `cnsa2-nss` / `0x0015` `eu-nato-hybrid`) wire, amplification, Merkle amortization, and `initcwnd=10` metrology reference. Single-host loopback/in-memory floors do **not** establish GA, 3-AZ Linux `netem` resilience, physical FIPS 140-3 HSM custody, `BIS CCATS`, `11n`, or `SASL PLAIN + TCP + acks=-1` broker parity.

---

## 1. Batched Wire Codec Metrology (`aoq_wire_batched_bench.rs`)

Source: [`aoq_wire_batched_bench.rs`](file:///Users/sac/smalt/crates/aoq-wire/tests/aoq_wire_batched_bench.rs) (`#![no_std]`, `#![forbid(unsafe_code)]`, zero deps, zero heap allocations in the hot loop, zero sleeps).

- **Timer Quantization Removal:** Timing `K = 1,000` operations inside each `Instant::now()` bracket (`WARMUP_BATCHES = 20`, `SAMPLE_BATCHES = 200`) eliminates the single-op `41.67 ns` (`1 / 24 MHz`) Apple Silicon counter floor, yielding an effective **`0.0417 ns/op`** measurement quantum.
- **Measured `--release` Single-Core Floors (`AoqPrefix`, `192 B`):**

| Operation | `min` | `p50` | `p95` | `p99` | `mean` | Throughput @ `p50` |
|---|---:|---:|---:|---:|---:|---:|
| **`encode`** | `7.958 ns` | **`9.458 ns`** | `9.666 ns` | `9.709 ns` | `9.216 ns` | `105.73M ops/s` (`20.30 GB/s`) |
| **`decode`** | `9.791 ns` | **`9.875 ns`** | `10.083 ns` | `10.209 ns` | `9.892 ns` | `101.27M ops/s` (`19.44 GB/s`) |
| **`validation_refusal`** (`BadProfile`) | `2.666 ns` | **`2.708 ns`** | `2.709 ns` | `3.334 ns` | `2.712 ns` | `369.28M ops/s` (`70.90 GB/s`) |

- **Measured `--release` (`lto=fat`, `env -i`) Single-Core Floors (`AoqPrefix`, `192 B`):** `encode p50 = 7.875 ns` · `decode p50 = 10.042 ns` · `refusal p50 = 1.417 ns`.
- **Red Witness in Loop:** `bad_buf` flips `profile_id` bytes `24..25` to `0x9999`, asserting `Err(WireError::BadProfile)` before sampling.
- **Scope Caveat:** In-memory `192 B` prefix codec only; excludes socket I/O, `AES-256-GMAC` verification, TLS 1.3 handshake, and disk durability.

---

## 2. Wire Amplification Table (`256..65536 B`)

Source: [`wire_amplification_contract.rs`](file:///Users/sac/smalt/crates/aoq-wire/tests/wire_amplification_contract.rs) and [`lib.rs`](file:///Users/sac/smalt/crates/aoq-wire/src/lib.rs) (`AOQ_PREFIX_LEN = 192 B`, `AOQ_MAX_PAYLOAD = 65,536 B`, `64 B` morsel alignment via `AoqPrefix::check_alignment/2`).

| Payload (`B`) | Pad (`B`) | `64 B` Morsels | Total Wire (`192 + payload + pad`) | Wire Amplification | Overhead (`%`) |
|---:|---:|---:|---:|---:|---:|
| `256` | `0` | `4` | `448 B` | `1.7500×` | `+75.00%` |
| `1,350` | `58` | `22` | `1,600 B` | `1.1852×` | `+18.52%` |
| `4,080` | `16` | `64` | `4,288 B` | `1.0510×` | `+5.10%` |
| `16,384` | `0` | `256` | `16,576 B` | `1.0117×` | `+1.17%` |
| `65,536` | `0` | `1,024` | `65,728 B` | `1.0029×` | `+0.29%` |

- **Fail-Closed Red Witness:** `AoqPrefix::check_alignment(payload, pad + 1)` returns `Err(WireError::BadAlignment)` across every row.
- **ARM64 Cacheline Note:** On Apple M3 Max (`128 B` cacheline), shared ring/queue slots storing the `192 B` prefix (`192 % 128 = 64`) use `256 B` (`2 × 128 B`) padded slots to prevent false sharing.

---

## 3. `SHA-512` Merkle + `ML-DSA-87` Amortization (`N = 1,024`)

Source: [`bench_merkle_pqc2.py`](file:///Users/sac/receipts/v26.12.20/canonical/bench_merkle_pqc2.py) (`SHA-512` Merkle tree over `768 B` `PccfV2` leaves; `MAX_DEPTH = 10`; `0xE607` `ERR_PCCFV2_768B_CONSERVATION_MISMATCH`, `6/6` Red Witnesses killed).  
Single-op anchors: `merkle_leaf(768B) p50 = 1.125 µs` · `pccf_v2_env_verify(704B) p50 = 1.416 µs` · `ml_dsa_87_sign_p50_anchor = 245.9 µs` *(supplied anchor, not re-benched live on-host)*.

| Metric | `N = 10` | `N = 64` | `N = 256` | **`N = 1,024`** |
|---|---:|---:|---:|---:|
| Payload (`N × 768 B`) | `7,680 B` | `49,152 B` | `196,608 B` | **`786,432 B`** |
| Merkle Build `p50` | `18.375 µs` | `109.417 µs` | `430.959 µs` | **`1,723.583 µs`** (`594,111 leaves/s`) |
| Batch Build + 1 `ML-DSA-87` Sig | `264.275 µs` | `355.317 µs` | `676.859 µs` | **`1,969.483 µs`** (`1.923 µs/leaf`) |
| Unbatched (`N × (1.125 + 245.9) µs`) | `2,470.250 µs` | `15,809.600 µs` | `63,238.400 µs` | **`252,953.600 µs`** |
| Amortization Speedup | `9.347×` | `44.494×` | `93.429×` | **`128.44×`** (`252,953.600 / 1,969.483`) |
| Merkle Verify `p50` | `9.083 µs` | `9.083 µs` | `9.166 µs` | **`9.292 µs`** |
| Detached Proof (`SHA-512`) | `256 B` (`4 × 64 B`) | `384 B` (`6 × 64 B`) | `512 B` (`8 × 64 B`) | **`640 B`** (`10 × 64 B`) |

- At `N = 1,024`, the sign-only anchor ratio (`245.9 / 1.923`) is `127.87×`; the full unbatched-to-batched ratio (`252,953.600 / 1,969.483`) is **`128.44×`** (`128.4365×`).

---

## 4. `initcwnd=10` Cold Flight Budget (`0x0014` `cnsa2-nss`)

Source: [`initcwnd_budget.ex`](file:///Users/sac/smalt/lib/smalt/aoq/initcwnd_budget.ex) and [`AOQ_V26_12_21_METROLOGY_NOTES.md`](file:///Users/sac/smalt/docs/reference/AOQ_V26_12_21_METROLOGY_NOTES.md).

- **Congestion Window Ceiling (`initcwnd = 10`):** Standard Ethernet IPv4+TCP (`1500 B` MTU, `1460 B` MSS) gives `10 × 1,460 B` = **`14,600 B`** (`14,480 B` with TCP timestamps; `14,400 B` IPv6; `14,280 B` IPv6+timestamps).
- **Cryptographic Component Sizes:** `ML-KEM-1024` ciphertext `1,568 B` + `ML-DSA-87` public key `2,592 B` + `ML-DSA-87` signature `4,627 B` (`ML-DSA-87` cert = `7,219 B`).

| Cold Handshake Chain | Flight Size | vs `14,600 B` Budget | Cold RTTs | `InitcwndBudget.check/1` |
|---|---:|---:|---:|---|
| **Leaf-only (`ca_count = 0`)** | **`13,414 B`** | **`-1,186 B` headroom** (`91.88%`) | **`1 RTT`** | `{:ok, report}` |
| **`+1` Intermediate CA (`ca_count = 1`)** | **`20,633 B`** | **`+6,033 B` overflow** (`+41.32%`) | **`2 RTT`** | `{:error, :initcwnd_overflow, report}` |

- **OTP 29 TLS Watchout:** Override `:ssl`'s default hybrid key-exchange group on every `0x0014` TLS path, and record TLS `1.3` wire cipher honestly as `TLS_AES_256_GCM_SHA384` beside `envelope_digest = "SHA-512"`.

---

## 5. Supporting Metrology Guards & Sample Floors

- **Kingman Queueing Guard (`0xE210`):** `rho_max = 0.80` (`rho / (1 - rho) = 4.00×` wait multiplier; enforced via exact cross-multiplication `5 * lambda <= 4 * mu`).
- **Exact `Decimal(prec=80)` `N_iid` Floors (`C = 0.95`):** `4n` (`10⁻⁴`) = `29,956` · `6n` (`10⁻⁶`) = `2,995,731` · `8n` (`10⁻⁸`) = `299,573,226`.
- **Execution Discipline:** Single foreground builder/compiler (`build_ceiling = 1`), pinned OTP `29.2.1` (`erts-17.1.4`) + Elixir `1.20.5-otp-29` inside `env -i`, ABI v2 `sha512:` (full 128 lowercase hex chars), and paired non-zero Red Witnesses for every positive claim.

---

## 6. Hermetic `env -i` Court, Fuzz & Formal Verification Results

- **`B2` Broker Court (`kafka_vs_aoq_court.erl`, `BURN_IN=30000`):**
  - `aoq_drain = 15,058.54 ops/s` · `alloc = 57.01 B/op` (vs `128.00 B/op` ceiling)
  - `kaf_acked = 41.44 ops/s` · `kaf_ff = 98,372.46 ops/s` · `R = 363.40` (`NON-PARITY` disclosed)
- **Differential Wire Fuzzing (Elixir vs Rust):**
  - `100,000`-frame Elixir fuzz: `50,000` valid + `50,000` invalid refused, `disagree = 0` (`92 ms`)
  - `1.2M` Rust fuzz: `0.05s`
- **`aoq-wire` `--release` (`lto=fat`):**
  - `encode p50 = 7.875 ns` · `decode p50 = 10.042 ns` · `refusal p50 = 1.417 ns`
- **`spar` Kani Verification (`ct_page_mux_4096_selects`):**
  - `0/203 failed` · `2/2 cover satisfied` (`608.5s`)
