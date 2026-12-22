# AoQ v26.12.21 Standing Ladder

Status: reference specification (`ga_eligible = false`, `crypto_mode = "SHA-512-CHAIN-PHASE0"`, `extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"`, `DCAT = false`, `dcat_enabled = false`).

## 1. Standing Ladder

Progression is fail-closed and strictly monotonic. A higher standing label must not be claimed until every gate and physical evidence artifact for that rung is present and verified in a hermetic `env -i` run with paired Red Witnesses exiting non-zero.

```text
PARTIAL_ALIVE -> ALIVE_PHASE0 -> ALIVE -> GA
```

| Rung | Label | Required Standing & Evidence |
| --- | --- | --- |
| 1 | `PARTIAL_ALIVE` | Subset of lanes green or mid-wave. Unverified or pending gates remain open. Never claim release readiness or full-stack parity. |
| 2 | `ALIVE_PHASE0` | Pure Elixir/Erlang transport (`0` `.py` runtime in `lib/`) and `#![no_std]` zero-dep `crates/aoq-wire/` compile and pass local unit/parity checks on OTP `29.2.1` (`erts-17.1.4`) and Elixir `1.20.5-otp-29`, with `SHA-512` ABI v2 (`*_sha512`, full 128-hex lowercase `sha512:`), and `anti-cheat scan` clean. Honest labels remain `crypto_mode = "SHA-512-CHAIN-PHASE0"`, `extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"`, `ga_eligible = false`. |
| 3 | `ALIVE` | All `ALIVE_PHASE0` requirements plus end-to-end authenticated transport evidence (`SASL PLAIN + TCP + acks=-1` brokers; never conflated with unauthenticated UDP benches), verified `0x0014` (`cnsa2-nss`) profile purity (including overriding OTP 29 `:ssl` default hybrid key exchange), and full Red Witness coverage. |
| 4 | `GA` | `ga_eligible = true` only when all `ALIVE` requirements are met **and** real physical evidence exists within the **physically controlled, air-gappable appliance boundary**: 3-AZ Linux `netem` soak on controlled appliance hardware (rented cloud 3-AZ `netem` runs are non-binding external comparison demos, never SLA proof), physical FIPS 140-3 HSM, `BIS CCATS`, and `11n` evidence. |

## 2. Physical Appliance, Ontology & TCB Boundaries

- **Physically Controlled, Air-Gappable Appliance Boundary:** Authoritative standing claims and SLA proof apply strictly inside the physically controlled, air-gappable appliance boundary. Rented cloud 3-AZ `netem` runs are non-binding external comparison demos only and never constitute SLA proof.
- **Ontology & Discovery Isolation:** `DCAT = false` and `dcat_enabled = false` are mandatory invariants (public W3C/IEEE ontologies only; zero private HTTP IRIs).
- **Silicon & Compiler Defect Disclaimer:** No standing rung or formal artifact certifies against silicon/hardware defects, microarchitectural or physical side channels, OS/BEAM runtime faults, or compiler/toolchain defects (`rustc`, LLVM, `erlc`, Lean 4 kernel/elaborator). Refer to `AOQ_V26_12_21_TCB_BOUNDARY.md` for the full closed-world Trusted Computing Base exclusions.

## 3. Execution Model (`build_ceiling = 1`)

- **Parallel Edit-Only Writers (Disjoint Files):** Multiple writer lanes edit disjoint files/paths in parallel against known contracts and interfaces. Writer lanes may read, create, and edit files, tests, scripts, templates, and config specs, and return their exact modified file list and notes.
- **Forbidden inside writer lanes:** `mix compile`, `mix test`, `mix deps.*`, `cargo build/check/clippy/test`, `lake build`, `leanchecker`, `erlc`, `anti-cheat`, `git add`, `git commit`, `git push`.
- **Single Builder / Compiler / Sealer (`build_ceiling = 1`, Foreground Only):** Strictly one process at a time touches `_build/`, `target/`, `.lake/`, `.git/index.lock`, or `anti-cheat`. It runs foreground, un-piped builds, `anti-cheat scan`, tests, Red Witnesses, `git commit -F`, `git push` (with `SAC_MANUAL_PUSH_ACK=1`), and `SHA-512` receipt sealing in `env -i`.
- **Batch errors once:** On build failure, dump the full error batch and dispatch one targeted parallel edit pass (max 2 cycles) rather than looping edit -> compile -> lint -> edit.

## 4. Weekend Rule (`0xE550`)

- Refusal code `0xE550` is reserved strictly for `REFUSAL_SYSTEM5_EXPLORE_HOLD_VIOLATION`.
- The Saturday–Sunday Pacific Time (`Sat–Sun PT`) blackout binds the **human operator only**.
- LLMs and automated agents are **never** blocked or held by the weekend blackout rule.
