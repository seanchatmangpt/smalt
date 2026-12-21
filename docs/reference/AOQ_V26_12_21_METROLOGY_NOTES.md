# AoQ v26.12.21 Metrology Notes

> Reference summary of packet budgets, cacheline alignment, statistical sample floors,
> queueing guards, and standing labels for `AoQ v26.12.21` in `~/smalt`.

## Standing Labels (Honest Disclosure)

- `ga_eligible = false`
- `crypto_mode = "SHA-512-CHAIN-PHASE0"`
- `extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"`

These labels remain in force until real 3-AZ Linux `netem`, physical FIPS 140-3 HSM,
`BIS CCATS`, and `11n` evidence exist. Do not conflate unauthenticated UDP benches with
`SASL PLAIN + TCP + acks=-1` brokers.

## 1. `initcwnd=10` Byte Budget

Initial congestion window (`initcwnd = 10` MSS segments) caps the first-RTT flight size:

- **Standard Ethernet (1500 B MTU, 40 B IPv4+TCP base):** `MSS = 1460 B` → `10 × 1460 B = 14,600 B`
- **With TCP timestamps (12 B options):** `MSS = 1448 B` → `10 × 1448 B = 14,480 B`
- **IPv6 (1500 B MTU, 60 B IPv6+TCP base):** `MSS = 1440 B` → `10 × 1440 B = 14,400 B`
- **IPv6 with timestamps (12 B options):** `MSS = 1428 B` → `10 × 1428 B = 14,280 B`

Envelope, framing, and cryptographic headers must stay within the active `initcwnd=10`
flight budget to avoid an extra RTT on cold connection startup.

## 2. `128 B` M3 Max Cacheline Padding (`256 B` Slot)

On Apple M3 Max, the L1/SLC cacheline size is **`128 B`** (not `64 B`).

- Shared hot-path ring/queue entries are padded to **`256 B` slots** (`2 × 128 B`).
- This prevents false sharing between adjacent producer/consumer slots and isolates
  write-heavy metadata from read-heavy payload headers across core clusters.

## 3. Exact `Decimal(prec=80)` `N_iid` Sample Floors

Minimum i.i.d. sample counts computed with `Decimal(prec=80)` (`⌈ln(α) / ln(1 - p)⌉` at
95% confidence, `α = 0.05`):

| Target error / failure rate (`p`) | Exact `N_iid` floor |
| --- | ---: |
| `10⁻⁴` | `29,956` |
| `10⁻⁶` | `2,995,731` |
| `10⁻⁸` | `299,573,226` |

## 4. `0xE210` Kingman Queueing Guard (`rho_max = 0.80`)

Refusal code `0xE210` enforces the Kingman `G/G/1` utilization ceiling:

- `rho_max = 0.80` (`ρ = λ / μ ≤ 0.80`)
- Above `ρ = 0.80`, expected wait time `E[W_q]` scales with `ρ / (1 - ρ)` and enters
  steep tail-latency amplification. Admitting load past `rho_max = 0.80` fails closed
  with `0xE210`.

## 5. Cryptographic & Integrity Constraints

- Digest algorithm: **`SHA-512` only** (full 128 lowercase hex chars, `sha512:` prefix).
