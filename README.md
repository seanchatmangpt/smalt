# Smalt

Smalt is a pure-Elixir, BEAM-native local cloud emulator: it stands up an ARM-style
control plane and hyperscaler data-plane wire protocols on loopback so SDKs, CLIs and
terraform-style tooling can be pointed at it without a cloud connection. The
`mix.exs` `description/0` puts it as "Pure-Elixir BEAM-native local substrate emulating
an ARM-style control plane and hyperscaler data-plane wire protocols for offline
testing." (`mix.exs`, version `26.11.14`). The tree also carries a Go adapter membrane
(`posh/`), a Go Terraform provider (`adapters/terraform-provider-smalt/`), a Rust CLI
(`cli/`), a Python CLI (`smalt-cli/`) and a Next.js console (`workspace/`).

Default listeners: ARM control plane on **9443**, TLS twin on **9444**, data plane on
**8443**, AMQP Service Bus on **5672**, Event Hubs on **5673**, read-only MCP tool
surface on **9545**. Since v26.11.14 the tree also has GCP (`lib/smalt/gcp`) and AWS
(`lib/smalt/aws`) emulator surfaces (`CHANGELOG.md`, `[26.11.14]`).

See `NOTICE.md` for the clean-room interoperability and trademark statement, and
`LICENSE.md` (P28-SIL v2.1.0) for terms. The license is identified by URN, not an SPDX
expression; `mix.exs` `package/0` notes hex publishing is blocked under it by design.

## Where the verdicts live

This README does not restate court verdicts; they go stale. Read them at the source:

- `CHANGELOG.md` — released windows; the latest entry is `[26.11.14] - 2026-11-14`.
- `docs/jira/<window>/RECEIPTS.md`, `docs/jira/v26.10.14/receipts/INDEX.md`, `PUBLISH_RECORD.md`,
  `FINAL.md` — per-window receipts; never hand-edited (see Wrap sequence).
- `docs/jira/v26.10.16/PUBLISH_RECORD.md` — hex publish standing.
- `docs/jira/v26.10.14/KNOWN_DIVERGENCES.md` — the canonical `KD-nn` register (the
  pointer files describe it as 94 rows, KD-01..KD-94; the table carries about 211 rows, counted
  by status class in `docs/jira/v26.10.14/KD_STANDINGS.md`); `docs/jira/v26.10.16/KNOWN_DIVERGENCES.md`
  and `docs/reference/kd-register.md` are pointers to it, not the register
  (`scripts/kd_flip.py` resolves `JIRA = docs/jira/v26.10.14`).
- `docs/jira/v26.10.31/00-charter.md` — the unification-dialect decision record
  (vendor-neutral public-cloud ontology core; the ARM face is reclassified as a posh
  dialect).

Standing facts that are structural rather than per-run: PQC attestation is not
provisioned. `Smalt.TrustProfile.profile/1` returns a typed
`{:refused, :PQC_NOT_PROVISIONED, _}` / `{:refused, :HYBRID_NOT_PROVISIONED, _}` for the
`:pqc` and `:hybrid` profiles (`lib/smalt/trust_profile/trust_profile.ex`). The affidavit
seal is classical-only: `Smalt.Affidavit.Seal.admit_and_seal/2` canonicalizes the
receipt (JCS-style JSON: sorted keys, compact separators) and seals it through the
affidavit WASM engine's `affi_admit_and_seal` export (`lib/smalt/affidavit/seal.ex`;
`priv/wasm/affidavit_wasm.wasm`). Nothing under `lib/smalt/affidavit/` names Merkle or
RS256 (`git grep -i 'rs256\|merkle' HEAD -- lib/smalt/affidavit` → no match).

## Part 1 — Hex package (`lib/` + `priv/`)

The hex package ships the runtime surface only: `lib/` and `priv/` plus `.formatter.exs`,
`mix.exs`, `README.md`, `LICENSE.md`, `LICENSE-P28-SIL.md`, `CHANGELOG.md`, `NOTICE.md`
(`mix.exs` `package/0` `files:`). Repository tooling — `scripts/`, `docs/`, `test/`,
`justfile.d/`, the `Justfile`, `posh/`, `adapters/`, `cli/`, `smalt-cli/`,
`workspace/` — does not ship; clone the repository for it.

Note on path deps (`mix.exs` `deps/0`): `graphlaw_ex` is declared only as
`{:graphlaw_ex, path: "../graphlaw/graphlaw_ex", only: [:dev, :test]}` — a sibling
checkout, dev/test scoped, with no vendored or optional fallback. `ash_graphlaw`
(`ash_graphlaw_dep/0`) resolves `ASH_GRAPHLAW_PATH` first, then the sibling
`../ash_graphlaw`, then the vendored `vendor/ash_graphlaw`, else `optional: true`.
A fresh clone compiles `lib/` without them; `mix test` and the GraphLawEx gate need the
siblings (or `ASH_GRAPHLAW_PATH` for `ash_graphlaw`).

### Ports and planes

| Plane | Default port | Config key | Owner module |
|---|---|---|---|
| ARM control (http) | 9443 | `:arm_port` | `Smalt.ArmGateway.Router` (`lib/smalt/arm_gateway/router.ex`) |
| ARM TLS twin (https) | 9444 | `:arm_tls_port` | `Smalt.TLS` + `TlsTwinDispatch` (`lib/smalt/application.ex`) |
| Data plane / egress (http) | 8443 | `:egress_port` | `Smalt.EgressRouter` (`lib/smalt/egress_router.ex`) |
| Service Bus (AMQP) | 5672 | `:amqp_port` | `Smalt.AmqpBroker` (`lib/smalt/messaging/amqp_broker.ex`) |
| Event Hubs (AMQP) | 5673 | `:event_hubs_port` | `Smalt.AmqpBroker` (`:eh` mode); `Smalt.Messaging.EventHubs` |
| MCP tools (JSON-RPC 2.0) | 9545 | `:mcp_port` | `Smalt.Mcp.Router` (`lib/smalt/mcp/router.ex`) |

Bind law: loopback only by default (`{127, 0, 0, 1}`); override with `SMALT_BIND_IP` or
`config :smalt, bind_ip:` (KD-54). Lane port bands and env overrides are in
`docs/reference/ports-and-planes.md`.

### Authentication

All HTTP planes honor `config :smalt, :auth_mode` (default `:enforce`,
`config/config.exs`):

- `:enforce` — HS256 Bearer from the emulator STS (`Smalt.Auth.Bearer`,
  `lib/smalt/auth/bearer.ex`); exp/aud/iss checked; 401 + ARM error envelope otherwise.
  The Cosmos plane additionally validates master-key Authorization headers and applies an
  optional RU throttle (`:cosmos_ru_limit`); the ARM plane applies a fixed-window 429
  throttle with `Retry-After` (`:arm_rate_limit`).
- `:anonymous` — explicit opt-out (the test suite sets it).

In enforce mode `x-forwarded-*` headers are honored only from
`config :smalt, :trusted_proxies` (fail-closed on direct connections). The STS
cross-seat trusted-authority set is VM-local (`:persistent_term`), so a substrate restart
implies re-authentication. CORS on 8443 is `config :smalt, :egress_cors_origins`
(default `["*"]`; configure an explicit allowlist otherwise). Exempt paths: `/oauth2/*`,
`/.well-known/*`, `/metadata/endpoints`, `/common/discovery/*`, `/tenant(s)`, `/attest/*`.

### Quickstarts by subsystem

Entry points with the config keys each surface reads.

#### Native enclave lifecycle (primary tier)

Entry: `Smalt.Enclave.Engine.apply/2` (`lib/smalt/enclave/engine.ex`) over
`Smalt.Enclave.Hcl.parse/1` (`lib/smalt/enclave/hcl.ex`). Read-your-write through
`Smalt.Store` (keyed ETS + DETS mirror; atomic `Smalt.Store.compare_and_swap/4`,
`lib/smalt/store.ex`). Config keys: `:lro_delay_ms`, `:lro_retention_ms`,
`:doctor_supervisor`. The wire tier is fail-closed: without a PASS trusted-machine gate it
exits `REFUSED[TIER-WIRE-UNAVAILABLE]` (exit 3), never degrades silently
(`docs/how-to/how-to-run-wire-parity.md`). Walkthrough:
`docs/tutorials/enclave-lifecycle.md`.

#### ARM gateway (9443)

Entry: `Smalt.ArmGateway.Router` (`lib/smalt/arm_gateway/router.ex`), with LRO
orchestration (`lib/smalt/arm_gateway/lro.ex`) and a `Sweeper`
(`lib/smalt/arm_gateway/lro_sweeper.ex`) draining `:lro_retention_ms` state. Config keys:
`:arm_port`, `:arm_rate_limit`, `:lro_delay_ms`, `:lro_retention_ms`,
`:lro_sweep_interval_ms`, `:rg_token_preserve_options`. Admitted api-version eras are
fenced by `Smalt.Metrics.version_admitted?/1` (`lib/smalt/metrics.ex`); an unadmitted era
refuses. Reference: `docs/reference/arm-gateway.md`.

#### Data plane (8443)

Entry: `Smalt.EgressRouter` (`lib/smalt/egress_router.ex`) dispatching the
`lib/smalt/data_plane/` services (Blob, Cosmos, Key Vault, KQL, Purview, Resource Graph,
Sentinel, SKR, VaultData). Config keys: `:egress_port`, `:blob_account_key`,
`:blob_catch_all_hosts`, `:cosmos_master_key`, `:kv_master_secret`,
`:skr_allow_legacy_header`, `:eventgrid_response_mode`, `:sentinel_dcr_strict`,
`:sentinel_forensic`, `:maa_measurement_baseline`, `:ledger_enforce_existence`.
Reference: `docs/reference/egress-data-plane.md`.

#### Service Bus (5672) and Event Hubs (5673)

Entry: `Smalt.AmqpBroker` (`lib/smalt/messaging/amqp_broker.ex`) — CBS/SAS auth over
`:sb_endpoint` with the HMAC key pinned by `:sb_shared_key` (nil = generated dev key
cached in `:persistent_term`). Config keys: `:sb_endpoint`, `:sb_shared_key`,
`:amqp_port`, `:amqp_sweeper_tick_ms`, `:amqp_sweeper_lock_grace_ms`.
Event Hubs: `Smalt.Messaging.EventHubs` (`lib/smalt/messaging/event_hubs.ex`) —
`send_event/3`, `receive_events/3`, checkpoint/lease functions in
`lib/smalt/messaging/event_hubs/checkpoints.ex`. Config keys: `:event_hubs_port`,
`:event_stream_dedup_ids`. Fixed partition set `["0", "1"]`, pinned by a real-SDK census.

#### MCP surface (9545)

Entry: `Smalt.Mcp.Router` (`lib/smalt/mcp/router.ex`). Read-only: every tool descriptor
carries `readOnlyHint`, and a mutating call is answered with the typed code
`ACTUATION_REFUSED` rather than executed. Config key: `:mcp_port`.

#### Affidavit / evidence seal

Entry: `Smalt.Affidavit.Seal.admit_and_seal/2` (`lib/smalt/affidavit/seal.ex`) —
JCS-style canonical JSON sealed through the affidavit WASM engine's `affi_admit_and_seal`
export (`priv/wasm/affidavit_wasm.wasm`); classical-only, and the `:pqc`/`:hybrid` trust
profiles refuse typed (`lib/smalt/trust_profile/trust_profile.ex`). The WASM engine surface
`Smalt.Affidavit.WasmEngine.call/2` (`lib/smalt/affidavit/wasm_engine.ex`) returns a
typed `{:error, :engine_unavailable}` when the engine is down. Config keys:
`:affidavit_wasm_path`, `:affidavit_wasm_pin_path`, `:receipt_signing_key`. Forge
refusals are typed `{:error, {:invalid_receipt, field}}` host-side. Reference:
`docs/reference/reference-affidavit-wasm.md`.

#### OCEL / telemetry

Entry: `Smalt.Ocel.EventRegistry` (`lib/smalt/ocel/event_registry.ex`), conformance
fitness (`lib/smalt/ocel/conformance.ex`), deviation admission
(`lib/smalt/ocel/deviation_admission.ex`). Telemetry contract:
`Smalt.Telemetry.SemConv.Registry` (`lib/smalt/telemetry/semconv/registry.ex`), NDJSON
emission via `lib/smalt/telemetry/ocel_ndjson.ex`. Config keys: `:ocel_dir`.

#### GraphLaw admission

Entry: `Smalt.GraphLaw.Validator` (`lib/smalt/graphlaw/validator.ex`). Config key:
`:graphlaw_engine`. GL28-2 adds a second fail-closed gate in front of the ARM router:
`Smalt.GraphlawEx.AdmissionGate` (`lib/smalt/graphlaw_ex/admission_gate.ex`), enabled
with `config :smalt, :graphlaw_ex_gate, enabled: true` (on in dev/test, default off in
prod). The gate rides the `graphlaw_ex` dev/test path dependency (see Part 1 note).

## Part 2 — Repository

### Bootstrap (fresh machine)

```sh
git clone https://github.com/seanchatmangpt/smalt
cd smalt
brew install asdf just terraform     # python3 ships with macOS / Xcode CLT
asdf plugin add elixir erlang && asdf install   # .tool-versions: elixir 1.20.4-otp-29, erlang 29.1.2
bash scripts/bootstrap.sh            # or `just bootstrap`
```

`scripts/bootstrap.sh` runs 8 idempotent stages: prerequisites (elixir/mix/terraform/
just/python3) → hex deps → compile → dev-environment check (`scripts/dev_env.sh --check`)
→ TLS material (`scripts/gen_dev_cert.sh`) → doctor `--fix` (`scripts/doctor.py`) → boot
smoke (substrate up → `GET /metadata/endpoints` → teardown) → proof test. Exit 0 green,
1 a stage failed (`[n/8]` names it), 2 missing prereq or held port, 124 typed timeout.
Port-bound stages need 9443 and 9545 free. Env template: `.env.example`; details:
`docs/FIRST_RUN.md`. `mix.exs` requires `elixir "~> 1.20"`.

### Day-to-day substrate

```sh
just doctor                      # preflight: deps, ports, certs, toolchain (~2s)
just up / just down              # foreground substrate (PID in /tmp/smalt.pid) / stop
just substrate-up / substrate-down / substrate-status   # flock-managed, lane-safe
just status                      # beams, listening ports, latest receipts (report-only)
```

`just up` sources `scripts/dev_env.sh` so the 9444 twin serves the dev CA-signed leaf
(a bare `mix run --no-halt` serves a self-signed cert the official SDKs reject). For
concurrent lanes use `substrate-up/down` (`scripts/substrate.sh`), not `just up`.

### Courts ladder

All recipes below are defined in the `Justfile` or an imported `justfile.d/*.just`
(`just --list` is the full set). Pass states are not stated here; see Where the verdicts
live.

| Recipe | What it runs |
|---|---|
| `just doctor` | `scripts/doctor.py` — environment and ports before anything else |
| `just test-offline` | `mix test` — unit suite, no sockets |
| `just test-wire` | RETIRED (exits 1 loudly); successor = `verification/` suites |
| `just test-sdk-smoke` / `just eh-smoke` / `just azsim-sdk` | RETIRED (exit 1 loudly); successor = `verification/ts` |
| `just tf-plan-smoke` | `scripts/tf_smoke.sh` — terraform fixture plans (77 = SKIPPED-NETWORK) |
| `just census` | `node --test verification/ts/census.test.cjs` + `verification/ts/sb-extra.probe.cjs` (live AMQP) |
| `just test-stress` | `mix test --include stress` — `:stress` tag bodies (justfile.d/28-stress.just) |
| `just mutation-court` | `scripts/mutation_court.py` — GraphLaw 422/400 gate non-vacuity (0/1/2) |
| `just invariant-gates` | `scripts/invariant_gates.py` — 7 fail-closed gates under `gates/` |
| `just naming-sweep` | `scripts/naming_sweep.sh` — tracked-file leak grep against an allowlist |
| `just verification-gates` | verification governance gates (justfile.d/32-verification.just) |
| `just court` | doctor + test-offline + tf-plan-smoke + bench-check + mutation-court + census + invariant-gates + naming-sweep + verification-gates + bin-opt-court + aoq-fence |
| `just court-x2` | two-green release receipt gate (~8 min, justfile.d/07-court-x2.just) |
| `just verify-all` | offline stages only (justfile.d/09-verify-all.just) |

All port-bound tiers boot their own substrate; run one at a time with the ports free.

### Invariant gates

Seven fail-closed gates under `gates/` (`just invariant-gates`): cosmos-etag-cas,
appconfig-etag-cas, blob-worm, ledger-chain, queue-capacity, lock-clamp and
test-isolation-leak (`gates/*_gate.py`). Each boots its own substrate on private ports;
a gate exits 0 only if the positive capture passes AND every negative fixture is refused
(`Justfile`, `invariant-gates` recipe). Receipts land in `tmp/invariant-gates/`.

### Shim courts

`scripts/shim_court/<name>_court.sh` — BASELINE → BEFORE → SHIM (marker `SHIM-COURT`
mandatory) → AFTER (the flip is the non-vacuity proof) → RESTORE (sha256 byte-exact,
fail-closed). `just shim-court <name>` / `just shim-courts` (justfile.d/18-shim-court.just).
A shim landed in `lib/` carries `# KD-COVERS: KD-nn`; register flips go through
`scripts/kd_flip.py --apply`, gated on a witness receipt newer than the shim's mtime.

### Benches

```sh
$ just bench            # scripts/bench.py — measures CTQs against a substrate it spawns
$ just bench-check      # scripts/bench_check.py — asserts tmp/bench-receipt.json
```

Run `just bench` before `just court` on a perf-relevant change; a stale-receipt
bench-check failure is remediated by `just bench`, never by editing the gate. Stress
harnesses: `just soak`, `just spike`, `just tls-churn` (`scripts/stress/`). Measured
bounds: `docs/STRESS/BOUNDS.md`.

### Planes (SMALT_PLANES)

`SMALT_PLANES` (comma list) or `config :smalt, :planes` selects a boot subset of the
known planes `control,data,integration,identity,aoq` (`lib/smalt/planes.ex` `@known`;
`:all` default, byte-identical boot). An unknown name refuses boot with
`{:invalid_plane, name}` via `Smalt.Planes.InvalidPlane`. Loader receipt:
`docs/jira/v26.10.18/receipts/azb-04-plane-loader.md`.

### Burn, stress and budget tiers

- Docker burn lanes under `docker/burn/` (justfile.d/30-burn.just): `just burn`,
  `burn-soak`, `burn-chaos`, `burn-matrix`, `burn-ring`, `burn-boot`, `burn-chaos-kill`,
  `burn-ocel`, `burn-clean`.
- `just test-stress` runs the `:stress`-tagged expensive bodies (recipe body in
  justfile.d/28-stress.just). `test/test_helper.exs` excludes only
  `:peer_two_node_court` and `:swarm_court`, not `:stress`.
- `just test-budget-seed` records the per-test timing manifest; `just test-budget`
  re-exports timings and fail-closed-checks regression above budget, deleted/renamed
  tests and unbudgeted new tests (`scripts/test_budget_gate.py`).

### HAVE supervisory engine

HAVE (L1) keeps the worker pool saturated: `scripts/have/pool_saturation_guard.py` counts
live mix and docker workers against the target pool and emits typed
`have_worker_fleet_active_count` alerts plus dispatch requests on deficit (it requests,
never spawns). Recipes `just have-*` (justfile.d/31-have.just: `have-guard`,
`have-watchdog`, `have-telemetry`, `have-status`, `have-install-crontab`); catalog and
crontab templates in `docs/reference/have-runbook.md`; ledger under `tmp/have/` (gitignored).

### Zero-sleep doctrine

`Process.sleep` is not acceptable test or production methodology: tests poll observables
via `SmaltTest.AssertEventually` (`test/support/assert_eventually.ex`). The law for
`lib/` (`scripts/sleep_gate.py`) is that every `Process.sleep` site must carry an
adjacent `# SLEEP-CLASS: <CLASS>` annotation from the audited census vocabulary
(SCHEDULING | POLL-STEP | SIGNALABLE-PENDING-REDESIGN | CONTRACT); annotation removal
re-fails the site. Six such sites exist under `lib/` at HEAD
(`git grep -n 'Process.sleep(' HEAD -- lib` → `egress/latency_plug.ex:88`,
`enclave/doctor.ex:249`, `enclave/state.ex:196`, `health.ex:95`,
`messaging/event_hubs.ex:652,677`), each annotated on the line above. Enforced by
`just sleep-gate` + `just sleep-gate-court` (justfile.d/29-sleep.just) and
`just sleep-gate-sdk[-court]` (justfile.d/33-sleep-gate-ext.just). Doctrine:
`docs/NO_SLEEP_DOCTRINE.md`.

### KD register and wrap sequence

Divergences get a `KD-nn` row in `docs/jira/v26.10.14/KNOWN_DIVERGENCES.md` (surface,
divergence, evidence receipt, close condition); `docs/jira/v26.10.16/KNOWN_DIVERGENCES.md`
and `docs/reference/kd-register.md` are pointers to it. `GAP(name)` tokens in
`docs/WIRE_PARITY.md` name OPEN gaps and disappear only with a closing receipt.

Wrap: lanes land per dependency order → receipt-gated register flips → fin sweep →
regenerate generated artifacts (`docs/ERROR_CODES.md` via `just gen-error-codes`;
per-milestone `RECEIPTS.md`, `docs/jira/v26.10.14/receipts/INDEX.md`, `BENCH_RESULTS.md`,
`SDK_MATRIX.md`) →
`just court-x2` → commits (`git commit -F <file>`) → `just publish-dry` → `FINAL.md`.
DoD gate: `just docs-dod-check` (justfile.d/12-docs-dod.just).

## Capability map (entry points, cited)

| Capability | Entry point | Notes |
|---|---|---|
| ARM gateway | `lib/smalt/arm_gateway/router.ex` | 9443 control plane; LRO in `lib/smalt/arm_gateway/lro.ex` |
| Egress data plane | `lib/smalt/egress_router.ex` | 8443; services under `lib/smalt/data_plane/` |
| Cosmos SQL | `lib/smalt/data_plane/cosmos/sql.ex` | `parse/2`, `eval_docs/2`, `run/3` |
| AMQP broker | `lib/smalt/messaging/amqp_broker.ex` | 5672 CBS/SAS |
| Event Hubs | `lib/smalt/messaging/event_hubs.ex` | `send_event/3`; leases in `event_hubs/checkpoints.ex` |
| Event stream | `lib/smalt/messaging/event_stream.ex` | dedup via `:event_stream_dedup_ids` |
| GCP / AWS surfaces | `lib/smalt/gcp`, `lib/smalt/aws` | v26.11.14 (CHANGELOG) |
| Store | `lib/smalt/store.ex` | `Smalt.Store.compare_and_swap/4`; DETS mirror |
| Enclave engine | `lib/smalt/enclave/engine.ex` | `apply/2`; HCL in `lib/smalt/enclave/hcl.ex` |
| Auth (Bearer) | `lib/smalt/auth/bearer.ex` | HS256 STS; `:auth_mode` |
| MCP (read-only) | `lib/smalt/mcp/router.ex` | `ACTUATION_REFUSED`; `readOnlyHint` |
| Affidavit seal | `lib/smalt/affidavit/seal.ex` | `admit_and_seal/2`; JCS canonical JSON via WASM `affi_admit_and_seal`; classical-only |
| Affidavit WASM | `lib/smalt/affidavit/wasm_engine.ex` | `call/2`; typed engine-unavailable |
| Trust profiles | `lib/smalt/trust_profile/trust_profile.ex` | `:pqc`/`:hybrid` typed refusals |
| GraphLaw | `lib/smalt/graphlaw/validator.ex` | admission; mutation-courted |
| GraphLawEx gate | `lib/smalt/graphlaw_ex/admission_gate.ex` | ARM-router fail-closed gate; `:graphlaw_ex_gate` |
| Policy | `lib/smalt/policy.ex` | deontic policy surface |
| OCEL registry | `lib/smalt/ocel/event_registry.ex` | fitness in `lib/smalt/ocel/conformance.ex` |
| P-PLAN tasks | `lib/smalt/pplan/task.ex` | durable task transitions |
| SemConv | `lib/smalt/telemetry/semconv/registry.ex` | telemetry contract |
| Metrics | `lib/smalt/metrics.ex` | api-version era fence |
| Security/trust | `lib/smalt/security/receipt_signer.ex` | attestation, confidential ledger, ledger writer |
| Runtime contracts | `lib/smalt/runtime_contracts.ex` | plus `lib/smalt/runtime_contracts/` |
| Semantic projection | `lib/smalt/semantic/resource.ex` | plus `lib/smalt/projection/` (`docs/SEMANTIC_PROJECTION.md`) |
| DSPy remediation | `lib/smalt/dspy/` | remediation surface |
| Ash extension | `lib/smalt/ash_extension/` | Ash integration surface |

## Repository layout (selected)

- `lib/smalt/` — runtime surface (Part 1); Erlang sources under `lib/smalt/pipeline` and
  `src/` (`mix.exs` `erlc_paths`)
- `posh/` — Go adapter membrane (`posh/README.md`); see POSH below
- `adapters/terraform-provider-smalt/` — Go Terraform provider (protocol 6)
- `cli/` — `smaltctl` Rust CLI generated from `cli/ontology.ttl`
- `smalt-cli/` — headless Python CLI companion; zero-actuation gate (AU-10) and four-gate
  verification runner (`smalt-cli/GATES.md`)
- `workspace/` — Sovereign Console: air-gapped Next.js evaluation console
  (`workspace/package.json`, `smalt-workspace`); only `127.0.0.1` endpoints are reachable
- `verification/ts/` — SDK census probes (successor to the retired `test/sdk-smoke` tier)
- `gates/` — invariant gates (negative-fixture contracts)
- `scripts/` — benches, shim courts, substrate manager, KD flip, doctor
- `docs/tutorials/` · `docs/how-to/` · `docs/reference/` · `docs/explanation/` — Diátaxis tree
- `docs/jira/<window>/` — per-milestone plans, receipts and wrap records

## Legal

Smalt is an independent, clean-room implementation of publicly documented wire protocols
for local testing. It is not affiliated with, sponsored by, or endorsed by any cloud
provider. Product and company names appearing in protocol strings are trademarks of their
owners, used solely for protocol compatibility. See `NOTICE.md`.

## License

Governed by the P28 Sovereign Invariant License (P28-SIL v2.1.0,
`urn:smalt:license:p28-sil:v2.1.0-sovereign`). No SPDX expression — the instrument is
identified by URN. See `LICENSE.md` and `LICENSE-P28-SIL.md`. The retired Apache-2.0 text
is preserved at `LICENSE-APACHE-2.0.md`.

## POSH — Go adapter membrane

POSH is the Go-side hyperscaler adapter membrane for smalt (`posh/README.md`): a Go module
under `posh/` that faces hyperscaler SDKs and talks to the Elixir core over a BEAM↔posh
membrane (unix socket `run/posh.sock`, length-prefixed JSON framing today). Protocol
translation only, zero domain state. It replaces the archived Elixir Terraform provider
spike with the Go provider under `adapters/terraform-provider-smalt`.

```
+----------------+   UDS JSON membrane   +----------------------+
|  smalt (BEAM)  | <-------------------> |  posh (Go module)    |
|  lib/smalt/    |                       |  Azure ARM face      |
+----------------+                       +----------+-----------+
                                                    |
                                         +----------v-----------+
                                         | adapters/            |
                                         | terraform-provider-  |
                                         | smalt (protocol 6)   |
                                         +----------------------+
```

Quickstart (run from the repo root; recipes in justfile.d/58-posh.just):

```sh
colima start           # docker daemon for kind (idempotent)
$ just posh-doctor     # prereq + substrate physician; builds posh/bin if absent
$ just posh-court      # DoD 7-stage ladder (vet .. zero-drift); 0 green / 1 FAIL / 3 SKIP
$ just posh-status     # one-glance typed status witness; exit 0 green / 2 RED
```

Prerequisites (`posh/README.md`): colima, kind + kubectl (cluster name pinned `smalt`),
Go 1.23+, Terraform >= 1.14 < 2 (provider dev_overrides). asdf Elixir 1.20.4 only for
BEAM-side tests; `ggen` optional (`posh-generate` only).

Landmines (`adapters/terraform-provider-smalt/README.md` troubleshooting table): the
readiness anchor is `/metadata/endpoints` (always-200); dev_overrides needs the TF >= 1.14
unlabeled attribute form (`posh-install` writes it); node disk fence 20000MB — `just
kind-prune` when `kind-images` refuses. Design, orders and receipts: `docs/jira/posh/`.

## See Also

- `docs/tutorials/enclave-lifecycle.md` — first-run lifecycle walkthrough
- `docs/how-to/dev-loop.md` — daily dev loop and private port allocation
- `docs/reference/ports-and-planes.md` — port law
- `docs/reference/just-recipes.md` and `docs/JUST_REFERENCE.md` — recipe reference
- `docs/reference/kd-register.md` — pointer to the KD register (`docs/jira/v26.10.14/KNOWN_DIVERGENCES.md`)
- `docs/explanation/architecture.md` — architecture
- `docs/FIRST_RUN.md`, `docs/DEV_ENV.md` — environment setup
- `CLAUDE.md` — agent operating notes for this repository

## Repository status

| Field | Value |
|---|---|
| As-of commit | `ebc78c64` (`git -C ~/smalt rev-parse HEAD` → `ebc78c644ed9ce7cfcbe42502cfe55b8c08a0016`) |
| Branch | `main` (`git -C ~/smalt branch --show-current`) |
| Primary language | Elixir — `.ex` 249,772 lines (993 files) and `.exs` 200,605 lines (820 files) are the two largest source extensions; next are `.py` 60,838 and `.go` 48,421. Command: `git -C ~/smalt grep -c '' HEAD -- '*.ex' \| awk -F: '{s+=$NF} END{print s}'` (swap the extension for the others) |
| Active source-line count | 682,432 lines across 3,108 files (`.ex .exs .erl .py .go .mjs .ts .cjs .sh .rs .just .tf .ttl .yaml .yml`; no `target/`, `node_modules/`, `_build/` or `deps/` paths are tracked at HEAD). Command: `git -C ~/smalt grep -c '' HEAD -- '*.ex' '*.exs' '*.erl' '*.py' '*.go' '*.mjs' '*.ts' '*.cjs' '*.sh' '*.rs' '*.just' '*.tf' '*.ttl' '*.yaml' '*.yml' \| awk -F: '{s+=$NF; n++} END{print s, n}'` → `682432 3108` |
| Last commit date | 2026-12-05 (`git -C ~/smalt log -1 --format=%cI` → `2026-12-05T23:03:14-08:00`) |
| Status | active |
| Status evidence | Last commit 2026-12-05, three days before this README was drafted (2026-12-08); the five preceding commits are all 2026-12-05 (`git log -5 --format='%h %cI'`) |

## Release status — `v26.12.21`

| Field | Value |
|---|---|
| Annotated tag | `v26.12.21` (`22547b9c`, `origin/main` `ahead = 0`) |
| `crates/aoq-wire` (`--release`) | `138/138` (`50` RW, `48` `be_offset_parity`) |
| `arrow_blackboard_test.exs` | `79/79` |
| ISO 20275 contract | `gleif_elf` `[A-Z0-9]{4}` |
| Standing | `PARTIAL_ALIVE` |
| `ga_eligible` | `false` |
| `crypto_mode` | `SHA-512-CHAIN-PHASE0` |
| `dcat_enabled` | `false` |
| Exposure boundary | `OWNED_LOCAL_UNPLUGGABLE_ONLY` |

Historical sections above (including the `2026-12-05` `Repository status` table at `ebc78c64`) are retained unchanged for provenance.
