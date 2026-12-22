# Smalt / AoQ v26.12.21 — `[EXCLUDED_NOT_POSSESSED]` Items & SLA/Receipt Boundary

> **Status:** Reference Catalog (`[EXCLUDED_NOT_POSSESSED]`)  
> **Standing Labels (Locked):** `ga_eligible = false` · `standing = "PARTIAL_ALIVE"` · `crypto_mode = "SHA-512-CHAIN-PHASE0"` · `extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"` · `DCAT = false`  
> **Operational Boundary:** Physically controlled, air-gappable appliance hardware only (`AOQ_V26_12_21_STANDING_LADDER.md`, `AOQ_V26_12_21_TCB_BOUNDARY.md`).

---

## 1. Purpose & Boundary Law

This catalog enumerates every external environment, hardware module, regulatory/accreditation artifact, third-party reference pin, and long-tail endurance run currently tagged **`[EXCLUDED_NOT_POSSESSED]`** for `~/smalt` (`AoQ v26.12.21`).

- **Fail-Closed Receipt Rule:** None of the items below exist on disk as sealed, possessed operational evidence today. Citing any of them as possessed, active, or SLA-backing in live receipts or release claims is an ungrounded-fact violation (`0xE501` `UNGROUNDED_FACT` / `RW-12` honest standing lock).
- **Wire Profile Note:** `crates/aoq-wire/` defines wire profile constants `PROFILE_CNSA2_NSS` (`0x0014`) and `PROFILE_EU_NATO_HYBRID` (`0x0015`) as framing identifiers only; defining a wire profile ID does **not** grant NATO, EUCC, or FIPS accreditation or exercise qualification.

---

## 2. `[EXCLUDED_NOT_POSSESSED]` Catalog

| # | Item | Tag | Category | Why Outside Today's SLA / Receipt Boundary |
|---:|---|---|---|---|
| 1 | **Rented 3-AZ clouds** (`c8g`/`c8gd` + `tc netem`) | `[EXCLUDED_NOT_POSSESSED]` | External / Shared Infrastructure | Operates outside physical ownership and air-gap disconnectability guarantees; no 3-AZ Linux `tc netem` run has been executed yet. Even when executed, rented public-cloud runs are **non-binding external comparison demos** only — never production SLA proof or a sole GA gate (`AOQ_V26_12_21_3AZ_CLOUD_PLAN.md`). |
| 2 | **Physical FIPS 140-3 L3/4 HSM** | `[EXCLUDED_NOT_POSSESSED]` | Hardware Custody / Crypto | No physical FIPS 140-3 Level 3 or Level 4 HSM is integrated, leased, or attested on appliance hardware. Runtime stays in `SHA-512-CHAIN-PHASE0` with software/host crypto excluded from the Lean 4 TCB (`AOQ_V26_12_21_BOARD_GO_NOGO.md`). |
| 3 | **`BIS CCATS`** | `[EXCLUDED_NOT_POSSESSED]` | Export Control | No U.S. Bureau of Industry and Security Commodity Classification Automated Tracking System (`BIS CCATS`) filing or formal export determination is on file (`AOQ_V26_12_21_BOARD_GO_NOGO.md`). |
| 4 | **EUCC lab cert** | `[EXCLUDED_NOT_POSSESSED]` | External Lab Certification | No accredited European Common Criteria (EUCC) evaluation laboratory certificate or evaluation artifact is possessed for `~/smalt` or `crates/aoq-wire/`. |
| 5 | **NATO QZBP** | `[EXCLUDED_NOT_POSSESSED]` | Coalition / NATO Compliance | No NATO QZBP compliance package, qualification record, or authority sign-off is possessed; wire profile constant `0x0015` (`eu-nato-hybrid`) is a frame tag only. |
| 6 | **CWIX / NCIA** | `[EXCLUDED_NOT_POSSESSED]` | Coalition Interop / Agency | No NATO Coalition Warrior Interoperability Exercise (`CWIX`) participation receipt or NATO Communications and Information Agency (`NCIA`) validation/interoperability sign-off is possessed. |
| 7 | **`avec-arrow 67c0ec1`** | `[EXCLUDED_NOT_POSSESSED]` | External Benchmark / Pin | The external `avec-arrow 67c0ec1` contender baseline is not integrated, executed, or sealed into local `env -i` parity receipts (`AOQ_V26_12_21_NUMBERS_AND_SOTA_REPORT.md`). |
| 8 | **`charon-aeneas/pins.lock`** | `[EXCLUDED_NOT_POSSESSED]` | Formal Extraction Boundary | `charon-aeneas/pins.lock` is empty and no `Bridge.lean` exists; `extraction_mode` remains `PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT`, placing any Rust-to-Lean correspondence outside today's verified TCB (`AOQ_V26_12_21_TCB_BOUNDARY.md`, `AOQ_V26_12_21_NUMBERS_AND_SOTA_REPORT.md`). |
| 9 | **`8n–11n` endurance runs** | `[EXCLUDED_NOT_POSSESSED]` | Statistical Tail Endurance | Zero-failure `Decimal(prec=80)` i.i.d. floors require `299,573,226` samples (`8n`) up to `299,573,227,354` samples (`11n`) at `C = 0.95` (and higher under `Kish DEFF` with measured `lag-1 ρ`). No `8n–11n` physical endurance runs exist on file (`AOQ_V26_12_21_NUMBERS_AND_SOTA_REPORT.md`, `AOQ_V26_12_21_METROLOGY_NOTES.md`). |

---

## 3. Receipt & Standing Enforcement

1. **Do Not Conflate Demos or Wire IDs with Custody/Accreditation:**
   - Unauthenticated loopback/UDP benches never substitute for `SASL PLAIN + TCP + acks=-1` broker durability.
   - Rented 3-AZ cloud runs never substitute for physically owned, air-gappable appliance evidence.
   - Wire profile constant `PROFILE_EU_NATO_HYBRID` (`0x0015`) never implies `NATO QZBP`, `CWIX/NCIA`, or `EUCC` certification.
2. **Mandatory Receipt Metadata:** Every live TOML receipt emitted under [`AOQ_V26_12_21_RECEIPT_TEMPLATE_SPEC.md`](./AOQ_V26_12_21_RECEIPT_TEMPLATE_SPEC.md) must retain `ga_eligible = false`, `crypto_mode = "SHA-512-CHAIN-PHASE0"`, `extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"`, and full `sha512:` (128 lowercase hex) `*_sha512` digests (`shasum -a 512` only).
3. **Cross-References:**
   - [AOQ_V26_12_21_STANDING_LADDER.md](./AOQ_V26_12_21_STANDING_LADDER.md)
   - [AOQ_V26_12_21_TCB_BOUNDARY.md](./AOQ_V26_12_21_TCB_BOUNDARY.md)
   - [AOQ_V26_12_21_BOARD_GO_NOGO.md](./AOQ_V26_12_21_BOARD_GO_NOGO.md)
   - [AOQ_V26_12_21_3AZ_CLOUD_PLAN.md](./AOQ_V26_12_21_3AZ_CLOUD_PLAN.md)
   - [AOQ_V26_12_21_NUMBERS_AND_SOTA_REPORT.md](./AOQ_V26_12_21_NUMBERS_AND_SOTA_REPORT.md)
   - [AOQ_V26_12_21_RECEIPT_TEMPLATE_SPEC.md](./AOQ_V26_12_21_RECEIPT_TEMPLATE_SPEC.md)
