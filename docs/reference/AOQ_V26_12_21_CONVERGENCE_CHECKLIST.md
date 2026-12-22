# AoQ v26.12.21 Convergence Checklist

- **Target:** `~/smalt` (`crates/aoq-wire/` `#![no_std]` zero-dep wire crate + pure Elixir/Erlang transport)
- **Standing:** `ga_eligible = false` | `crypto_mode = "SHA-512-CHAIN-PHASE0"` | `extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"`
- **Toolchain:** Erlang/OTP `29.2.1` (`erts-17.1.4`), Elixir `1.20.5-otp-29`, `/opt/homebrew/bin/python3.13 -I`, `/Users/sac/.cargo/bin/anti-cheat`, `shasum -a 512` ONLY.

> **Scope note:** This checklist tracks the 5 exact non-convergence defects blocking `AoQ v26.12.21` cutover and enforces the strict `P13 -> P11` cutover order. Do **not** declare GA eligibility or skip any gate until real 3-AZ Linux `netem`, physical FIPS 140-3 HSM, `BIS CCATS`, and `11n` evidence exist.

---

## 1. Five Non-Convergence Defects

| # | Defect | Invariant / Failure Mode | Required Remediation & Gate |
|---|---|---|---|
| **D1** | **ABI v2 `*_sha512` Digest Width / Prefix Drift** | Truncated 64-hex digests or banned non-SHA-512 prefixes accepted instead of full 64-byte (128 lowercase hex char) `sha512:` digests (`0xE820`). | Enforce full 128-hex lowercase `sha512:` across `aoq-wire`, Elixir transport, and `ash_graphlaw` boundary; reject banned prefixes and truncated digests fail-closed with a paired Red Witness exiting non-zero in `env -i`. |
| **D2** | **`0x0014` (`cnsa2-nss`) Profile Contamination** | Excluded algorithms (`SLH-DSA` / `FIPS 205`, banned hash families, `ML-DSA-65`, `ML-KEM-768`) or OTP 29 `:ssl` default hybrid key exchange reachable on `0x0014` paths. | Restrict `0x0014` to `SHA-512`, `AES-256-GCM/GMAC`, `HKDF-SHA-512`, `ML-KEM-1024`, `ML-DSA-87`, and stateful `RFC 8554 LMS`/`XMSS` (`SP 800-208`) verify-only (`0x02`). Explicitly override OTP 29 `:ssl` key exchange on every `0x0014` TLS path. |
| **D3** | **Toolchain / Bytecode Shadowing** | Default `PATH` resolves `/Users/sac/.asdf/shims/erl` (`17.1.1`) or Elixir `1.19.5` OTP-28 bytecode mixed with OTP `29.2.1` (`erts-17.1.4`). | Run all build, test, and verification gates inside hermetic `env -i` pinning `/opt/homebrew/opt/erlang/bin/erl` (`29.2.1` / `erts-17.1.4`) and Elixir `1.20.5-otp-29`. |
| **D4** | **Positive-Only / Non-Hermetic Verification** | Tests pass with mocks, stubbed signers, `Process.sleep` / `:timer.sleep` races, or unauthenticated UDP benches conflated with `SASL PLAIN + TCP + acks=-1` brokers. | Remove mocks/sleeps; pair every positive check with a Red Witness that exits non-zero in `env -i`. Keep bench labels honest and distinct from authenticated broker runs. |
| **D5** | **Receipt / Standing Metadata Drift** | Live TOML receipts missing `[receipt_meta]`, forged `[projection_seal]`, or premature promotion of `ga_eligible` / `crypto_mode` / `extraction_mode`. | Emit pure TOML with `[receipt_meta]` only (never forge `[projection_seal]`); retain `ga_eligible = false`, `crypto_mode = "SHA-512-CHAIN-PHASE0"`, and `extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"` until external evidence lands. |

---

## 2. Strict `P13 -> P11` Cutover Order

Cutover **MUST** proceed strictly in order: **`P13` completes and verifies green before `P11` begins.** Do not interleave or invert.

### Phase 1: `P13` (Complete & Verify First)
- [ ] All 5 non-convergence defects (**D1–D5**) resolved in disjoint edit-only lanes (zero per-edit compiles/lints inside writer lanes).
- [ ] Single foreground builder (`build_ceiling = 1`) executes inside hermetic `env -i`:
  - [ ] `crates/aoq-wire/` `#![no_std]` zero-dep build and tests pass.
  - [ ] Elixir/OTP `29.2.1` (`erts-17.1.4`) / Elixir `1.20.5-otp-29` compile and tests pass.
  - [ ] `/Users/sac/.cargo/bin/anti-cheat scan` passes (compact text output; zero findings).
  - [ ] Paired Red Witnesses for **D1–D5** exit non-zero in `env -i`.
- [ ] `P13` receipt sealed with `shasum -a 512` (pure TOML, `[receipt_meta]`).
- [ ] Trunk-only `main` committed via explicit paths (`git add <paths>`, never `git add -A`) and `git commit -F <msgfile>`.

### Phase 2: `P11` (Gated on `P13` Green Receipt)
- [ ] Verify `P13` receipt digest (`shasum -a 512`) and standing fields before starting `P11`.
- [ ] Execute `P11` cutover step against the verified `P13` artifact.
- [ ] Re-run foreground `env -i` parity verification (`OTP 29.2.1`, `Elixir 1.20.5-otp-29`, `anti-cheat scan`, `0xE820` digest purity).
- [ ] Confirm `ahead = 0` after `SAC_MANUAL_PUSH_ACK=1` (`0xE541`) push.

### Rollback Rule
- Fail closed immediately if any `P13` or `P11` gate fails.
- Roll back via targeted `git restore -- <path>` only (never `git reset --hard`, `git stash`, `git rebase`, `git clean -fd`, or `rm -rf`).

---

## 3. Convergence Landings

| Commit / Gate | Landed Changes | Standing |
|---|---|---|
| `0aefb509` | TLS `0x0014` `verify_peer` + strict `0xE820` enforcement; `rdf_projector.ex` `:sha512` digest switch; `aoq_calver_antialias_gate.sh` & `aoq_no_blake3_gate.sh` fail-closed gates; `cli/Cargo.lock` regenerated; physically controlled air-gappable appliance framing. | `ga_eligible = false` |
| `B2` | `57.01 B/op`, `30k` burn-in PASS. | `ga_eligible = false` |
| `100k` fuzz | `disagree=0`. | `ga_eligible = false` |
| `affidavit` | `DISASM_RC=0`. | `ga_eligible = false` |
| `spar` | Kani `0/203`. | `ga_eligible = false` |
| `C0` | `EmitRust.lean` (`10/10`). | `ga_eligible = false` |
