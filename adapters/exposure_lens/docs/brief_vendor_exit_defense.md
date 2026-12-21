# Buyer Brief: Vendor-Exit Defense (`exposure_lens`)

**Audience:** Chief Operating Officers · Procurement & Strategic Sourcing · Litigation & Privacy Counsel
**Package:** `adapters/exposure_lens` (`smalt v26.12.18`, Phase 0)
**Standing:** `ga_eligible = false` · `key_custody_level = "PHASE0_WORKSTATION"` · `earl_passed = 0`, `earl_failed = 0`, `earl_untested = 42`
**Notice:** Technical control brief only. **Not legal, tax, accounting, or audit advice.** Automated refusal gates cannot issue certified opinions (`0xEA0A`).

---

## Executive Summary

Enterprise vendor exits fail when commercial notice deadlines, legal preservation holds, cryptographic key custody, and third-party provenance are tracked in disconnected spreadsheets. `adapters/exposure_lens` provides a **fail-closed, single-writer dossier state machine** (`ExposureLens.DossierServer`, `wip_ceiling = 1`) backed by a read-only, SHA-512-sealed policy projection (`generated/exposure_policy.toml`, drift refusal `0xE811`). Every gate returns `{:error, {code, reason}}` and leaves `lease_epoch` unchanged (`+0`) until prerequisites are verified.

*What this is not:* a production-certified WORM storage appliance, HSM-backed key manager, or legal counsel substitute. At Phase 0, operators supply boolean verification attestations into the gate surface; independent third-party assurance and hardware custody are out of scope for this workstation build.

---

## Control Surface (`VW-01`..`VW-25`)

| Defense Area | Vector Coverage (in `adapters/exposure_lens`) | Module / Gate | Refusal Code(s) |
| :--- | :--- | :--- | :--- |
| **Clean-room provenance & ToS guard** | `VW-02`, `VW-03` — requires `ni:///sha-512;...` public-spec digest; blocks restricted benchmark publication and trademark/UI cloning | `CleanRoomLedger.register_adapter/1` | `0xEA0B` |
| **Commercial & exit-timing exposure** | `VW-04` (auto-renewal notice window), `VW-05, 07..09` (bundle parent ref, clawback expiry, SLA/indemnity delta, entity scope), `VW-14, 15` (tax nexus review, expiring prepaid credits); plus `VW-04..15` engine checks (integer traffic bps, open drop-trigger retirement block, `IAS 36` before `IAS 37`, `ASC 842` vs `ASC 420-10` mutual exclusion, `Item 303` maturity sum, EU Data Act Art. 29 zero switching fee on/after `2027-01-12T00:00:00Z`) | `ExposureGate` · `MeteringTap` (explicit `:DIRECT` / `:PROXIED` / `:BATCH` origin class) | `0xEA01`, `0xEA03`, `0xEA06`, `0xEA09`, `0xEA0C`, `0xEA0D`, `0xEA0E`, `0xEA0F`, `0xE896` |
| **WORM legal hold, GDPR Art. 28 & teardown** | `VW-18`, `VW-21`, `VW-22`, `VW-25` — blocks teardown without WORM parity and GDPR Art. 28 receipt; blocks destructive deletion/compaction under active preservation hold; blocks cutover without exportable keys and tested IdP fallback | `ExitSafetyGate` · `DossierServer` (WAL + `AOD2` SHA-512 footer) | `0xEA11`, `0xEA12`, `0xEA13`, `0xE503` |
| **Governance, disclosure & role separation** | Supporting cross-cutting controls across the `VW-01`..`VW-25` lifecycle (disjoint 3-principal separation, anti-self-waiver, human counsel attestation, cross-channel `source_graph_sha512` lock, `G_VAULT` secret redaction). Vectors without dedicated named Elixir modules remain governed by policy constraints and human review (`earl_untested = 42`). | `RoleFence` · `DisclosureSealer` · `PolicyLoader` | `0xE541`, `0xE546`, `0xE549`, `0xEA07`, `0xEA08`, `0xEA0A`, `0xE811` |

---

## Core Buyer Protections

1. **Preservation Hold & WORM Parity (`FRCP 37(e)`, `SEC 17a-4`, `FINRA 4511`)** —
   `DossierServer.engage_preservation_hold/2,3` flips `preservation_hold_active` to `true` and persists an `AOD2`-authenticated WAL envelope (SHA-512 payload digest, monotonic `lease_epoch`). Under an active hold, `ExitSafetyGate.check_destructive_op/1` and `check_teardown/1` fail closed with `0xEA12`. Separately, teardown requires `worm_parity_verified == true` (`0xEA11`). *Buyer boundary:* `exposure_lens` enforces the state-machine lock and records attestation flags; buyers remain responsible for underlying immutable storage configuration and retention schedules required by `FRCP 37(e)`, `SEC 17a-4`, and `FINRA 4511`.

2. **GDPR Art. 28 Return / Erasure Receipts (`0xEA11`)** —
   `ExitSafetyGate.check_teardown/1` refuses cloud teardown (`{:error, {0xEA11, :missing_gdpr_art28_receipt}}`) unless `gdpr_art28_receipt_verified == true`. This prevents premature deprovisioning before a processor return/erasure receipt is recorded and reviewed by Procurement and Privacy Counsel.

3. **Key Exportability & IdP Fallback (`0xEA12`, `0xEA13`)** —
   Before cutover or dossier closure (`:CLOSED_ATTESTED`), `ExitSafetyGate.check_cutover/1` requires both `key_exportable_verified == true` (`:non_exportable_keys`) and `idp_fallback_tested == true` (`:idp_fallback_untested`), refusing otherwise with `0xEA13`. Combined with `0xEA11` (teardown parity/receipt) and `0xEA12` (hold freeze), a vendor exit cannot advance to closure while cryptographic custody or identity recovery remains unverified.

4. **Clean-Room Provenance (`0xEA0B`)** —
   `CleanRoomLedger.register_adapter/1` requires a valid 100-byte `ni:///sha-512;...` digest referencing public specifications, and refuses adapters flagged with restricted benchmark publication or trademark/UI cloning (`0xEA0B`).

---

## Key Limitations & Phase 0 Standing

| Item | Current Value | Implication for Buyers |
| :--- | :--- | :--- |
| **GA Eligibility** | `ga_eligible = false` | Evaluation / Phase 0 workstation use only; not GA-approved |
| **Key Custody** | `PHASE0_WORKSTATION` | No HSM/KMS or CNSA 2.0 / EU-NATO hardware binding claimed |
| **Policy Seal** | `SHA-512-CHAIN-PHASE0` | `generated/exposure_policy.toml` (`chmod 0444`, `blank_nodes = 0`, `dcat_enabled = false`) verified against `schema/exposure_policy.ttl` |
| **Deferred Vectors** | `RW-ERRC-06`, `RW-ERRC-10`, `RW-ERRC-11`, `GAP-APPL-12` | Open locally (e.g., `dl_dualroute.rs` parity marked `earl:untested`) |
| **Legal / Audit Opinions** | `0xEA0A` enforced | Human counsel approval and named `counsel_principal_id` required for any certified-opinion attestation |
