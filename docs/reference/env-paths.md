# env-paths

Environment variables that locate sibling checkouts, wasm artifacts, and consumer
harnesses after the client-split. Derived by grep over `lib/`, `test/`, `scripts/`,
`mix.exs`. Paths are never hard-coded in committed text; absent siblings produce loud
typed skips (exit 3 in scripts), never fake passes.

## Variables

### `ASH_GRAPHLAW_PATH`

- Default: unset; then `../ash_graphlaw`, then `vendor/ash_graphlaw`, else optional dep
- Effect: Path dep override for `ash_graphlaw`; always honored when set
- Where read: `mix.exs` (`ash_graphlaw_dep/0`)

### `FMAM_WASM_PATH`

- Default: `config :smalt, :fmam_wasm_path`, then `priv/fmam.wasm`
- Effect: Locates `fmam.wasm`; none found gives `{:error, {:fmam_wasm_unavailable, tried}}`
- Where read: `lib/smalt/fmam/wafer.ex` (`resolve_paths/1`)

### `FMAM_SHA256SUMS_PATH`

- Default: `config :smalt, :fmam_sha256sums_path`, then `priv/SHA256SUMS`
- Effect: Locates the checksum manifest verified against the wasm; none gives
  `:fmam_sha256sums_unavailable`
- Where read: `lib/smalt/fmam/wafer.ex` (`resolve_paths/1`)

### `SMALT_SIM_SRVE_ROOT`

- Default: `config :smalt, :sim_srve_root`, then `../srve` from the repo root
- Effect: Root of the srve checkout used by the servengine contract-probe sim
- Where read: `lib/smalt/servengine_sim/ai_elements/contract_probe_sim.ex`

### `FNOX_ROOT`

- Default: `../fnox` relative to the repo root
- Effect: fnox checkout; gatemask vectors read from `fixtures/gatemask_vectors.json`, loud skip if
  absent
- Where read: `test/gatemask_test.exs`

### `GGEN_MARKETPLACE_ROOT`

- Default: `../ggen-marketplace`
- Effect: Marketplace checkout; AOQ layout-drift court reads `packs/aoq-pack/ontology.ttl`, loud
  skip if absent
- Where read: `test/courts/aoq_layout_drift_court.exs`

### `CGAP_ROOT`

- Default: `../cgap` (relative to the repo's parent)
- Effect: cgap checkout; flatbuf court reads `crates/cgap-arrow/tests/data/elixir_schema_fb.hex`
- Where read: `test/smalt/aoq/arrow/flatbuf_court_test.exs`

### `ARCUS_ROOT`

- Default: none
- Effect: Documentation-only reference in test headers naming the Go membrane source of ported
  laws (`internal/dialect/azure/*`, blake3 vectors)
- Where read: `test/integration/blob_xml_error_test.exs`, `blob_sharedkey_test.exs`,
  `test/smalt/posh/blake3_vectors_test.exs` (comments)

### `COURTROOM_CONSUMER`

- Default: unset
- Effect: Must be non-empty or the p08 harness and kind gate print `[SKIP]` and exit 3
- Where read: `scripts/p08_kind_gate.sh`, `scripts/p08_harness.sh`

### `SMALT_AOQ_NIF_CGAP_ROOT`

- Default: `config :smalt, :aoq, cgap_root:`, then `../cgap`
- Effect: cgap root for the AOQ NIF build; not found is a refusal
- Where read: `scripts/build_aoq_nif.sh`

### `SMALT_DEV_TLS`

- Default: see Unverified
- Effect: see Unverified
- Where read: no read site found

## Resolution order

Where a config fallback exists the order is: explicit option, env var, application
config, conventional sibling or `priv/` path. Env always wins over config.

## Unverified

- `SMALT_DEV_TLS`: grep over `lib/`, `test/`, `scripts/`, `config/` found no reader at
  the time of writing. The TLS dev material is produced by `scripts/gen_dev_cert.sh`
  into `.smalt/tls/`. Fill this row once the reader lands.
- `ARCUS_ROOT` appears only in comments, not as a runtime read.

## See Also

- `docs/jira/v26.12.2/client-split/GAP_CLOSURE_PLAN.md`
- `CLAUDE.md` (Env setup)
