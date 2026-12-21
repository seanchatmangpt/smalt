# Exposure Lens Outreach Templates (`smalt v26.12.18`, Phase 0)

Every template in this file carries the same hard honesty floor:

- `ga_eligible = false`
- `key_custody_level = "PHASE0_WORKSTATION"`
- `crypto_profile_oid = "urn:oid:1.3.6.1.4.1.0.20.2"`
- Deterministic gate checks only — no formal certification or general-availability claims.

## Companion Artifacts & Verification Commands

- Policy artifact: [`../generated/exposure_policy.toml`](../generated/exposure_policy.toml)
- Schema / ODRL policy: [`../schema/exposure_policy.ttl`](../schema/exposure_policy.ttl)
- Forward-chaining rules: [`../rules/exposure_ifr.n3`](../rules/exposure_ifr.n3) · [`../rules/exposure_ifr.sql`](../rules/exposure_ifr.sql)
- Seal wrapper: [`../bin/seal_exposure_policy.sh`](../bin/seal_exposure_policy.sh)
- Signal builder: [`../lib/exposure_lens/outreach_asset.ex`](../lib/exposure_lens/outreach_asset.ex)
- Gate implementation: [`../lib/exposure_lens/exposure_gate.ex`](../lib/exposure_lens/exposure_gate.ex)
- Test suite: [`../test/exposure_lens_test.exs`](../test/exposure_lens_test.exs)
- Run from `adapters/exposure_lens`: `mix test` and `./bin/seal_exposure_policy.sh`

---

## 1. EU Data Act `2027-01-12` (GC / CFO)

- **Signal:** `:eu_data_act_fee` · **Refusal code:** `0xEA09` (plus `0xE548` custody floor)
- **Subject:** Pre-`2027-01-12` check for EU Data Act Art. 29 switching-fee exposure

Hi {{Name}},

With the EU Data Act Art. 29 zero switching-fee cutoff landing on `2027-01-12T00:00:00Z`, contracts or renewal quotes that still carry egress or switching charges create immediate legal and budget variance.

We built a small, deterministic gate in `smalt v26.12.18` (`ExposureLens`) that checks switching-fee posture against the `2027-01-12T00:00:00Z` cutoff and fails closed with `0xEA09` before renewal execution. It runs locally against your own contract inputs with integer-only arithmetic and no ambient clock.

Current standing: `ga_eligible = false`, `key_custody_level = "PHASE0_WORKSTATION"`, `crypto_profile_oid = "urn:oid:1.3.6.1.4.1.0.20.2"`. Outputs are deterministic gate checks only, not legal advice or a formal compliance certification.

Happy to walk through a 15-minute dry run on one anonymized renewal packet, or you can inspect it directly:
- Policy & cutoff: [`../generated/exposure_policy.toml`](../generated/exposure_policy.toml)
- Signal brief: [`../lib/exposure_lens/outreach_asset.ex`](../lib/exposure_lens/outreach_asset.ex) (`:eu_data_act_fee`)
- Reproduce locally (`cd adapters/exposure_lens`): `mix test`

Best,
{{Sender}}

---

## 2. Vendor Exit / Audit Demand (COO / Procurement)

- **Signal:** `:auto_renewal_window` / `:control_inheritance_gap` / `:indirect_access_audit` · **Refusal codes:** `0xEA0D`, `0xEA0C`, `0xEA0F`
- **Subject:** Blocking missed renewal windows and incomplete bundle exits

Hi {{Name}},

Vendor exit and indirect-access audits usually hurt because three checks happen too late: unacknowledged auto-renewal notice deadlines (`0xEA0D`), incomplete bundle exits missing parent commitments or clawbacks (`0xEA0C`), and unreviewed local execution / expiring prepaid credits (`0xEA0F`).

`ExposureLens` (`smalt v26.12.18`) turns those checks into explicit, fail-closed refusals with exact day-count countdowns and pure integer accounting—never silently advancing `lease_epoch`.

Honesty disclosure: this is a Phase 0 workstation custody artifact (`ga_eligible = false`, `key_custody_level = "PHASE0_WORKSTATION"`, `crypto_profile_oid = "urn:oid:1.3.6.1.4.1.0.20.2"`). It reports deterministic gate outcomes only and does not replace external audit or procurement counsel.

If you have an upcoming renewal or exit notice, we can run a quick read-only evaluation on redacted metadata:
- Gate logic: [`../lib/exposure_lens/exposure_gate.ex`](../lib/exposure_lens/exposure_gate.ex)
- SQL & N3 rules: [`../rules/exposure_ifr.sql`](../rules/exposure_ifr.sql) · [`../rules/exposure_ifr.n3`](../rules/exposure_ifr.n3)
- Verify locally (`cd adapters/exposure_lens`): `mix test`

Best,
{{Sender}}

---

## 3. WORM Legal Hold / GDPR Art. 28 (Privacy / Litigation Lead)

- **Signal:** `:worm_legal_hold` · **Refusal code:** `0xEA0B`
- **Subject:** Deterministic WORM legal-hold boundary check for processor exits

Hi {{Name}},

During processor offboarding or GDPR Art. 28 data-return/deletion disputes, the hardest failure mode to defend is premature deletion or lease-epoch drift while a legal hold is still active.

In `ExposureLens` (`smalt v26.12.18`), our legal-hold boundary gate refuses premature deletion or epoch advancement with `0xEA0B` whenever an active hold covers the target scope. The decision is pure, repeatable, and bound to a sealed policy artifact (`ni:///sha-512;` digest).

Standing and limits: `ga_eligible = false`, `key_custody_level = "PHASE0_WORKSTATION"`, `crypto_profile_oid = "urn:oid:1.3.6.1.4.1.0.20.2"`. These checks document deterministic gate behavior on workstation custody only; they are not a legal opinion or accredited retention certification.

Details if you want to review before a brief call:
- Sealed policy & digest: [`../generated/exposure_policy.toml`](../generated/exposure_policy.toml)
- Signal brief: [`../lib/exposure_lens/outreach_asset.ex`](../lib/exposure_lens/outreach_asset.ex) (`:worm_legal_hold`)
- Reproduce locally (`cd adapters/exposure_lens`): `mix test` and `./bin/seal_exposure_policy.sh`

Best,
{{Sender}}

---

## 4. CI/Security Assurance & AST Honesty Gates (CISO / Security Architect)

- **Signal:** `:fips_honesty_check` / `:control_inheritance_gap` · **Refusal codes:** `0xE501`, `0xE548`, `0xE895`, `0xE896`
- **Subject:** Enforcing cryptographic custody honesty in CI/CD policy gates

Hi {{Name}},

Security questionnaires and pipeline badges routinely drift ahead of actual key custody—claiming higher assurance profiles or production readiness while keys still sit on developer workstations.

`ExposureLens` (`smalt v26.12.18`) wires honesty directly into its schema, N3 forward-chaining rules, and wire codec: attempting to pair `PHASE0_WORKSTATION` custody with an ineligible crypto profile OID (`urn:oid:1.3.6.1.4.1.0.20.1`) or promoting general availability fails closed (`0xE548` / `0xE895` / `0xE896`). It also runs a prohibited-overclaim check on generated outreach briefs.

Exact posture of this artifact: `ga_eligible = false`, `key_custody_level = "PHASE0_WORKSTATION"`, `crypto_profile_oid = "urn:oid:1.3.6.1.4.1.0.20.2"`. No formal FIPS/CMVP validation or production GA claim is made.

Inspect and re-run the gates directly:
- Policy rules & schema: [`../rules/exposure_ifr.n3`](../rules/exposure_ifr.n3) · [`../schema/exposure_policy.ttl`](../schema/exposure_policy.ttl)
- Overclaim & signal builder: [`../lib/exposure_lens/outreach_asset.ex`](../lib/exposure_lens/outreach_asset.ex)
- Run locally (`cd adapters/exposure_lens`): `./bin/seal_exposure_policy.sh` and `mix test`

Best,
{{Sender}}

---

## 5. SBIR / Gov Standards Evaluation (Program Manager)

- **Signal:** `:fips_honesty_check` / `:item_303_disclosure` · **Refusal codes:** `0xE501`, `0xE548`, `0xE896`, `0xEA03`, `0xEA06`
- **Subject:** Reproducible Phase 0 policy-seal evaluation (`smalt v26.12.18`)

Hi {{Name}},

For technical evaluations where reproducibility and honest readiness levels matter more than slideware, we packaged `ExposureLens` (`smalt v26.12.18`) as a self-contained Phase 0 reference adapter:

- RDF/ODRL policy schema with zero blank nodes (`rapper` verified)
- Deterministic EYE forward-chaining closure + pinned `ggen 26.11.5` generation
- External `ni:///sha-512;` digest sealing via `/usr/bin/openssl`
- Integer-only gate tests with explicit hex refusal codes and zero ambient clocks

Current readiness statement: `ga_eligible = false`, `key_custody_level = "PHASE0_WORKSTATION"`, `crypto_profile_oid = "urn:oid:1.3.6.1.4.1.0.20.2"`. This is a Phase 0 workstation evaluation artifact with no formal government certification claims.

Reproduce the full seal and test suite locally:
- Companion policy & schema: [`../generated/exposure_policy.toml`](../generated/exposure_policy.toml) · [`../schema/exposure_policy.ttl`](../schema/exposure_policy.ttl)
- Seal wrapper: [`../bin/seal_exposure_policy.sh`](../bin/seal_exposure_policy.sh)
- Commands (`cd adapters/exposure_lens`): `./bin/seal_exposure_policy.sh` and `mix test`

Happy to share a short technical walkthrough aligned to your evaluation criteria.

Best,
{{Sender}}
