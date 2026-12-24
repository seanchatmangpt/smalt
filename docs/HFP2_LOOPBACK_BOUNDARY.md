# HFP2 Loopback Boundary, Single-Core vs Full-Chip Separation, and `autonomic_loop.ex` 16/16 Parity

- **Document ID**: `HFP2_LOOPBACK_BOUNDARY` (Agent `H038`, Wave `W4`)
- **Repository**: `/Users/sac/smalt` (HEAD `a8377d50`)
- **Standing**: `PARTIAL_ALIVE`
- **GA Eligible**: `false`
- **Release Face Mode**: `PAPER_FIRST_PRIVATE_IMPL`
- **FOSS Steward Exemption Claimed**: `false`
- **Outer TLS Profile**: `0.20.3` (loopback boundary contract identifier in `Smalt.AutonomicLoop`)

> **Scope & Standing Notice.** This document records verified loopback-isolation boundaries, explicit single-core versus full-chip separation, and the 16/16 transition-law parity of `Smalt.AutonomicLoop` (`lib/smalt/autonomic_loop.ex`). It does **not** claim `ALIVE` standing, GA eligibility, HSM custody, FIPS validation, `10^8`/`10^9` soak receipts, or 12-core speedups. The companion Lean 4 v4.36.0 seal (`/Users/sac/hfp2-lean/receipts/hfp2_lean_seal.toml`) covers formal proof modules (`WAVE_SEALED_PASS`, `ga_eligible = false`, `macos_lake_check_status = "HOST_SANDBOX_UNSUPPORTED_MACOS"`); it does not elevate `smalt` runtime standing above `PARTIAL_ALIVE`.

---

## 1. Loopback Isolation Boundary

`smalt` operates as a local loopback substrate for offline verification and adapter conformance; it does not dial external cloud endpoints (`docs/explanation/architecture.md:4-20`). Loopback isolation is partitioned into **enforced in code** versus **deployment-time configuration**:

### 1.1 Enforced in Code (Verified in Repo)

| Surface | File | Enforcement |
| --- | --- | --- |
| Loopback host predicate | `lib/smalt/identity/saml_idp.ex:425-434` (`loopback_host?/1`) | Strips `[`/`]`; accepts exact `"localhost"`, IPv4 `127.0.0.0/8` via `:inet.parse_address/1`, and IPv6 `::1` (`{0, 0, 0, 0, 0, 0, 0, 1}`). Rejects look-alike hostnames (`127.attacker.com`, `127.0.0.1.evil.com`, `127.1.2.3.example.org`). |
| SAML ACS destination gate | `lib/smalt/identity/saml_idp.ex:395-416` (`validate_acs/1`) | Requires `http`/`https` on a loopback host (or exact match in `:saml_idp` `:allowed_acs`); rejects non-loopback hosts with `{:error, "ACS_NOT_LOOPBACK"}` and control characters/malformed URIs with `{:error, "INVALID_ACS"}`. |
| OIDC redirect URI gate | `lib/smalt/identity/oidc_authorize.ex:127-155, 241` (`validate_redirect_uri/1`) | Delegates host check to `Smalt.Identity.SamlIdp.loopback_host?/1`; refuses non-loopback URIs with `{:error, {400, "invalid_request", "redirect_uri not allowed (loopback or allowlisted only)"}}`. |
| SAML listener bind parser | `lib/smalt/identity/saml_idp.ex:633-639` | Maps `nil` / `"loopback"` to `{127, 0, 0, 1}`. |
| Redirect loopback test court | `test/smalt/identity/redirect_loopback_test.exs:1-49` | Tests 4 refused look-alike `127.*` hostnames and 8 genuine loopback URIs against both `OidcAuthorize.validate_redirect_uri/1` and `SamlIdp.validate_acs/1`. *(Not executed in this run due to missing `Plug.Conn` under `mix test --no-deps-check`; see §4.)* |

### 1.2 Deployment-Time / Config-Gated Properties (Honest Limits)

- **Listener bind address is not globally forced to loopback**: As recorded in `docs/archive/DEP_AUDIT.md:31-35`, `"loopback-only"` is a deployment-time property for general listeners — runtime configuration controls the bind address, and any non-loopback bind expands the exposure boundary beyond local processes.
- **Configured loopback defaults**: `config/config.exs:78` sets `config :smalt, :sb_endpoint, "sb://127.0.0.1:5672"`.
- **Trust shim scope**: The macOS DYLD trust shim documented in `docs/explanation/architecture.md:69` and `docs/explanation/two-tier-enclave.md:13-30` is fingerprint-pinned and loopback-gated; it covers local loopback TLS only.
- **Edge admission is fail-closed in `AutonomicLoop`, not yet wired globally**: `Smalt.AutonomicLoop.admit_edge/2` (`lib/smalt/autonomic_loop.ex:259-269`) enforces `outer_tls_terminated === true` before validating the 64-byte `AOSL` header. It is a pure function with no socket listener, no TLS terminator, and no integration into `Smalt.Storage.ShmRing` or `Smalt.GraphlawEx.AdmissionGate`.
- **Shared-memory ring is local-host only**: `Smalt.Storage.ShmRing` (`lib/smalt/storage/shm_ring.ex` + `native/shm_ring/smalt_shm_port.c`, mapped in `docs/LOOP_0XAUTO_V26_12_19.md` and `docs/ARROW_BLACKBOARD.md`) uses a POSIX `MAP_SHARED` file (`SMALT_SHM_DIR`, `/dev/shm`, or `System.tmp_dir!()`) over a `{:packet, 4}` Erlang Port capped at `16 MiB`. It provides single-host IPC only — no remote transport, no cross-node replication, and no direct bridge to `AutonomicLoop`.

---

## 2. Single-Core vs Full-Chip Separation

HFP2 claims in `smalt` strictly separate **single-core deterministic semantics** from **multi-core / full-chip execution**:

| Axis | Single-Core / Loopback Boundary (Observed) | Full-Chip / Multi-Core Execution (Unverified / Out of Scope) |
| --- | --- | --- |
| Execution model | Pure functional, deterministic transitions (`Smalt.AutonomicLoop`, zero external deps, zero shared mutable state, zero network I/O). | Multi-core scheduler scaling, NUMA placement, cross-socket cache coherency, lock-free contention under load. |
| Memory / IPC | Single-process call validation; `ShmRing` exists separately as a single-host `MAP_SHARED` SPSC ring (`head`/`tail` release-acquire) without `AutonomicLoop` wiring. | Hardware-enforced memory isolation across cores, DMA/IOMMU, kernel-bypass NIC offload, multi-node consensus. |
| Timing & throughput | Unit test execution completed in `0.2s` (`17 passed`) on one local Elixir/OTP 29 host (`[smp:16:16]` runtime available, pure synchronous/async unit tests only). | **No 12-core speedup claim.** **No `10^8` or `10^9` soak receipt.** **No latency percentile SLA.** |
| Cryptography & custody | No HSM custody, no FIPS validation, no live TLS termination inside `AutonomicLoop`; `tls_profile` is the constant string `"0.20.3"`. | Hardware root-of-trust, FIPS 140-3 module validation, production key ceremony, remote attestation. |
| Test isolation | `autonomic_loop_test.exs` runs standalone via `elixir -r` with zero dependencies. | Full-chip integration across `ShmRing` + `AdmissionGate` + `Smalt.Store` + external cloud-parity adapters is **not** wired (`docs/LOOP_0XAUTO_V26_12_19.md:86`, `docs/ARROW_BLACKBOARD.md:57-60`). |

### Boundary Rule

A passing result on the single-core loopback/adapter boundary **never** promotes to a full-chip, multi-core, soak, or GA claim. Any future promotion requires independent, reproducible receipts bound to real hardware runs without modifying this separation rule.

---

## 3. `Smalt.AutonomicLoop` (`lib/smalt/autonomic_loop.ex`) 16/16 Parity

`Smalt.AutonomicLoop` implements the closed 5-stage autonomic cycle (`1: :sense`, `2: :plan`, `3: :admit`, `4: :actuate`, `5: :receipt`) with `KappaVerdict` (`1: :admit`, `2: :refuse`, `3: :partial`) and fixed posture constants:

- `standing() == :PARTIAL_ALIVE`
- `ga_eligible?() == false`
- `release_face_mode() == "PAPER_FIRST_PRIVATE_IMPL"`
- `foss_steward_exemption_claimed?() == false`
- `tls_profile() == "0.20.3"`

### 3.1 Verification Command & Result (Observed)

1. Full Mix test command attempted:
   ```sh
   cd /Users/sac/smalt && mix test test/smalt/autonomic_loop_test.exs test/smalt/identity/redirect_loopback_test.exs --no-deps-check
   ```
   **Result**: Failed to compile unrelated modules (`Plug.Conn` / `Igniter.Mix.Task` not loaded in the default build environment; `lib/smalt/apim.ex` compile error). No `redirect_loopback_test.exs` pass is claimed from this run.
2. Standalone zero-dependency ExUnit verification:
   ```sh
   cd /Users/sac/smalt && elixir -e 'ExUnit.start()' -r lib/smalt/autonomic_loop.ex -r test/smalt/autonomic_loop_test.exs
   ```
   **Environment**: `Erlang/OTP 29 [erts-17.1.1]`, `Mix 1.20.4`.
   **Result**: `Finished in 0.2 seconds (0.2s on load, 0.00s async, 0.00s sync)` — **`Result: 17 passed`** (1 contract-posture/standing test + all 16 transition-law cases).

### 3.2 16-Case Transition-Law Parity Matrix (`test/smalt/autonomic_loop_test.exs:74-267`)

| Case | Transition / Scenario | Expected Outcome | Status |
| --- | --- | --- | --- |
| 1 | `Sense(1) -> Plan(2)`, identical nonzero epoch, `kappa ∈ {1,2,3}` (incl. `validate_loop_transition/5` alias) | `:ok` | PASS |
| 2 | `Plan(2) -> Admit(3)`, identical nonzero epoch, `kappa ∈ {1,2,3}` | `:ok` | PASS |
| 3 | `Admit(3) -> Actuate(4)`, `KappaVerdict.Admit(1)`, identical epoch (incl. `u64_max`) | `:ok` | PASS |
| 4 | `Actuate(4) -> Receipt(5)`, identical nonzero epoch, `kappa ∈ {1,2,3}` | `:ok` | PASS |
| 5 | `Receipt(5) -> Sense(1)`, `to_epoch == from_epoch + 1`, no `u64` overflow (incl. `u64_max - 1 -> u64_max`) | `:ok` | PASS |
| 6 | `from_stage ∉ 1..5` (incl. `0, 6, -1, 255, :sense, "1", nil, 1.0`); Rule 1 precedes Rules 2 & 3 | `{:error, 0xE547}` | PASS |
| 7 | `to_stage ∉ 1..5` (incl. `0, 6, -1, 255, :plan, "2", nil, 2.0`); Rule 1 precedes Rules 2 & 3 | `{:error, 0xE547}` | PASS |
| 8 | `kappa ∉ 1..3` (incl. `0, 4, -1, 255, :admit, "1", nil, 1.0`); Rule 2 precedes Rules 3 & 6 | `{:error, 0xE501}` | PASS |
| 9 | `from_epoch == 0` or outside `1..u64_max` (or non-integer); Rule 3 precedes Rule 6 | `{:error, 0xE546}` | PASS |
| 10 | `to_epoch == 0` or outside `1..u64_max` (or non-integer) | `{:error, 0xE546}` | PASS |
| 11 | `5 -> 1` epoch mismatch (`1->1`, `1->3`, `2->1`) or `u64` overflow (`u64_max -> u64_max`, `u64_max -> u64_max + 1`) | `{:error, 0xE546}` | PASS |
| 12 | Forward step (`1->2`, `2->3`, `3->4`, `4->5`) with epoch drift; precedes `kappa != 1` check on `3 -> 4` | `{:error, 0xE546}` | PASS |
| 13 | `Admit(3) -> Actuate(4)` with `KappaVerdict.Refuse(2)` at identical epoch | `{:error, 0xE812}` | PASS |
| 14 | `Admit(3) -> Actuate(4)` with `KappaVerdict.Partial(3)` at identical epoch | `{:error, 0xE812}` | PASS |
| 15 | All remaining stage pairs in `1..5 × 1..5` (both same-epoch and cross-epoch) | `{:error, 0xE547}` | PASS |
| 16 | Closed cycle `run_cycle/1` + `close_cycle/2`: valid OCEL 2.0 -> `0.20.3` edge -> 64B `AOSL` -> receipt (`PARTIAL_ALIVE`, `ga_eligible: false`), bad OCEL -> `0xE501`, unterminated TLS -> `0xEB0A` (precedes bad `AOSL`), misaligned `AOSL` (`offset_bytes: 32`) -> `0xEB10`, `kappa ∈ {2,3}` -> `0xE812` | Matches contract | PASS |

**Parity summary**: `16/16` law cases passed (`17/17` ExUnit tests including posture/constants check).

---

## 4. Refusal-Code Authority & ARD §4 Collisions

The **single authority** for refusal codes is `/Users/sac/sjira/rules/graphlaw/refusal_registry.toml`. This document mints **zero** new refusal codes.

### 4.1 Explicit ARD §4 Collision Flags

| Code | Status in `sjira/rules/graphlaw/refusal_registry.toml` | Collision / Action Required |
| --- | --- | --- |
| `0xE201` | No matching row found in `refusal_registry.toml` (entire `0xE20x`–`0xE21x` grep returned empty). | **ARD §4 collision flag.** Do not mint locally; allocate or reconcile solely in `refusal_registry.toml`. |
| `0xE501` | `owner = "planlaw"`, `name = "UNGROUNDED_FACT"`, `status = "foreign_do_not_emit"`, `namespace = "planlaw:0xE501"`, `planlaw_variant = "E501_UngroundedFact"`. Registry line 1288–1294 already records `cacp_claimed_code = "0xE501"` colliding and proposing `PROPOSED:0xE130` (`ERR_ALIGNMENT_VIOLATION`). | **ARD §4 collision flag.** `Smalt.AutonomicLoop` locally names `0xE501` as `:E501BadEnvelope`; conflicts with foreign `planlaw` ownership. |
| `0xE502` | `owner = "planlaw"`, `name = "BAD_SLICE"`, `status = "foreign_do_not_emit"`, `namespace = "planlaw:0xE502"`, `planlaw_variant = "E502_BadSlice"`. Tombstone note (D-i 2026-12-13): RFC-L1BB conservation-mismatch; planned move to `0xE51x`. | **ARD §4 collision flag.** Do not emit under non-`planlaw` semantics. |
| `0xE503` | `owner = "planlaw"`, `name = "BAD_OPCODE"`, `status = "foreign_do_not_emit"`, `namespace = "planlaw:0xE503"`, `planlaw_variant = "E503_BadOpcode"`. | **ARD §4 collision flag.** Do not emit under non-`planlaw` semantics. |
| `0xE893` | `owner = "sjira"`, `name = "CHRONON_FIBO_ACTUS_DRIFT"`, `status = "active"`, `spec = "CHRONON-FIBO-RFC-0001"`, `oid = "urn:oid:1.3.6.1.4.1.0.20.2.893"`. | **ARD §4 collision flag.** Locked to FIBO/ACTUS business-day drift; do not reuse for unrelated HFP2 semantics. |

### 4.2 Additional Drift Observed in `Smalt.AutonomicLoop` (Read-Only Observation)

Without editing `lib/smalt/autonomic_loop.ex` or minting codes, the following codes referenced in `autonomic_loop.ex:49-54` differ from `/Users/sac/sjira/rules/graphlaw/refusal_registry.toml`:

- `0xE546`, `0xE547`: registered as `owner = "unregistered"`, `name = "UNREGISTERED"`, `status = "reserved_no_emit"` (lines 555–564).
- `0xE812`: registered as `owner = "sjira"`, `name = "VACUOUS_TEST"`, `status = "active"` (lines 926–930), **not** `E812IfrRefusal`.
- `0xEB0A`, `0xEB10`: no matching rows found in `refusal_registry.toml`.

Resolution of these mappings belongs exclusively to a future registry-authority update in `sjira/rules/graphlaw/refusal_registry.toml` followed by adapter realignment.

---

## 5. Open Gaps & Non-Claims

1. **No runtime wiring**: `Smalt.AutonomicLoop` is not wired into `Smalt.Storage.ShmRing`, `Smalt.GraphlawEx.AdmissionGate`, `Smalt.ArrowBlackboard`, or `Smalt.Store`.
2. **No global loopback bind lock**: General listener bind addresses remain runtime-configurable (`docs/archive/DEP_AUDIT.md:33-35`).
3. **Full `mix test` blocked in default shell env**: `mix test --no-deps-check` failed compilation due to unloaded `Plug.Conn` / `Igniter.Mix.Task`; `redirect_loopback_test.exs` was inspected statically but not executed in this run.
4. **No standing promotion**: `standing = PARTIAL_ALIVE`, `ga_eligible = false`, `release_face_mode = "PAPER_FIRST_PRIVATE_IMPL"`, `foss_steward_exemption_claimed = false`.
5. **No unreceipted hardware/soak/crypto claims**: No `10^8`/`10^9` soak receipts, no 12-core speedups, no HSM custody, and no FIPS validation are claimed here.
