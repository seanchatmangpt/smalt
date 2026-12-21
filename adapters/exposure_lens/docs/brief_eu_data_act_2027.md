# EU Data Act `2027-01-12` Switching-Fee Ban & Recital 89 Proportionality
**Commercial Buyer Brief — `smalt` Exposure Lens (`adapters/exposure_lens/`, Phase 0)**  
**Audience:** General Counsel · EU Compliance Leads · Chief Financial Officers

> **Standing & Legal Notice:** `ga_eligible = false` · `key_custody_level = "PHASE0_WORKSTATION"` · `crypto_mode = "SHA-512-CHAIN-PHASE0"` · **Not legal advice.** This brief summarizes software-enforced accounting and compliance gates in `adapters/exposure_lens/`. It is not a legal opinion, regulatory certification, or assurance report. `ExposureLens.RoleFence.check_human_opinion/1` refuses certified-opinion claims without human counsel sign-off (`0xEA0A`).

---

## Executive Exposure: Why `2027-01-12` Matters
Starting **`2027-01-12T00:00:00Z`** (`eu_data_act_cutoff_utc`), the EU Data Act (Article 29) prohibits cloud and data-processing switching charges, while **Recital 89** requires proportionality review on early-termination penalties.

Without deterministic pre-exit controls, enterprises face three distinct failure modes:
- **General Counsel:** Unreviewed early-termination penalties lack an auditable proportionality record; unapproved legal characterizations risk improper reliance (`0xEA0A`).
- **EU Compliance Leads:** Post-cutoff switching fees slip past contract closeout without timestamp-locked refusal evidence or verifiable policy lineage.
- **CFOs:** Floating-point rounding, mismatched disclosure numbers across board/earnings/filings, and unflagged auto-renewal (`120`-day notice window) or prepaid-credit expiries distort exit reserves.

## What `ExposureLens` Enforces Today (Verified in Source)
| Control | Implementation | Refusal / Guarantee |
| :--- | :--- | :--- |
| **Post-cutoff switching-fee ban** | `lib/exposure_lens/exposure_gate.ex` (`check_eu_switching_fee/3`) via explicit `ClockPort` UTC timestamps (zero ambient clock) | Refuses any `fee_minor > 0` on/after `2027-01-12T00:00:00Z` with **`0xEA09`** (`:eu_switching_fee_forbidden_post_cutoff`) |
| **Recital 89 proportionality gate** | `check_eu_switching_fee/3` checks `early_termination_penalty_minor` against `recital_89_proportionality_verified === true` | Refuses `penalty > 0` lacking review with **`0xEA09`** (`:missing_recital_89_proportionality_review`) |
| **Exact integer math** | `ExposureGate` rejects binary floats across fees, penalties, traffic ratios, and `Item 303` maturity sums | Refuses floats or mismatched sums with **`0xE896`** (`:binary_float_forbidden`) |
| **Read-only sealed policy** | `generated/exposure_policy.toml` (`chmod 0444`, generated from `schema/exposure_policy.ttl`, `blank_nodes = 0`, `dcat_enabled = false`) | Any digest mismatch triggers **`0xE811`** (`:policy_toml_drift`) via `PolicyLoader` |
| **Canonical content lock** | 100-char **`ni:///sha-512;`** URI (`source_graph_sha512`) validated by `WireCodec.validate_ni_sha512/1` (`0xE882`) | `DisclosureSealer.verify_cross_channel_lock/1` enforces one digest across board, earnings, and filing outputs (`0xEA07`) |
| **Adjacent exit & filing gates** | `ExitSafetyGate` (`0xEA11` WORM/GDPR Art. 28, `0xEA12` preservation hold, `0xEA13` key exportability); `ExposureGate` (`0xEA0D` auto-renewal, `0xEA0C` bundle/clawback, `0xEA0F` tax/credits) | Every refusal returns `{:error, {code, reason}}` and does **not** advance `lease_epoch` |

**Pinned Policy Snapshot (`generated/exposure_policy.toml`, mode `0444`):**
- `source_graph_iri`: `urn:uuid:0193c8a0-e201-7000-8000-000000000001`
- `source_graph_sha512`: `ni:///sha-512;qvyW2g1dG4JKvW0aUXev9Ij08vST33D3EenLRgpRhfIf4zY0n0a71perTg14XCxR-TNE8kprW-xKHJeSVkDw2Q`
- `eu_data_act_cutoff_utc`: `2027-01-12T00:00:00Z` · `auto_renewal_notice_days`: `120` · `materiality_floor_minor`: `10000000`
- `crypto_profile_oid`: `urn:oid:1.3.6.1.4.1.0.20.2` (`PROFILE-EU-NATO-HYBRID`; CNSA 2.0 is refused on Phase 0 workstations via `0xE548`)

## Verification Status & Honest Limits
- **Test command:** `cd adapters/exposure_lens && mix test --no-deps-check --no-start`
  - Clean sealed baseline reported: **`27 passed, 0 failed`**.
  - Live working-tree run (`2026-12-20`): **`26/27 passed, 1 failed`** — `T1` refused with **`0xE811`** (`:policy_toml_drift`) due to an uncommitted edit in `lib/exposure_lens/policy_loader.ex` adding `:stderr_to_stdout` to `Port.open`. `0xEA09` and all other 25 tests passed.
- **Standing (`[verification_standing]`):** `ga_eligible = false` · `earl_passed = 0` · `earl_failed = 0` · `earl_untested = 42` · deferred vectors: `RW-ERRC-06`, `RW-ERRC-10`, `RW-ERRC-11`, `GAP-APPL-12`.
- **Custody & sealing limits:** No HSM/KMS custody (`PHASE0_WORKSTATION`), no FIPS 140-3 CMVP certificate (`0xEA16` blocks uncertified claims), and `WireCodec.seal_via_affidavit/2` fails closed with `0xE605` when `Smalt.Affidavit.Seal` is absent.
- **Human judgment required:** Software gates verify recorded timestamps, integer amounts, and boolean review flags; legal interpretation of EU Data Act scope, Recital 89 proportionality, and contractual enforceability remains strictly with qualified human counsel.

## Recommended Next Steps for Buyer Evaluation
1. **Run the offline gate locally** against a clean tree (`mix test --no-deps-check --no-start`) and confirm `generated/exposure_policy.toml` mode `0444`.
2. **Inventory vendor contracts** with EU switching clauses, early-termination penalties, and auto-renewal notice dates before **`2027-01-12`**.
3. **Define counsel sign-off criteria** for `recital_89_proportionality_verified` and `human_counsel_approved` before relying on any dossier output in governance review.
