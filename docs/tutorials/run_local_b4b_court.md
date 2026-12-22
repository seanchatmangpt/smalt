# Run the Local B4B Court (`env -i` Replay)

This tutorial walks through a clean-checkout, hermetic `env -i` replay of the
local AoQ v26.12.21 byte-for-byte court in `~/smalt`: verifying the `385 B` and
`131 B` golden hex fixtures, confirming `768 B` parity boundaries, running the
`B1` batched timing check, and exercising the fail-closed Red Witness.

By the end of this tutorial you will have:

1. Executed `scripts/verify_v26_12_21_byte_for_byte.sh` in `env -i` and confirmed
   the `385 B` (`aoq_26_12_21_golden.hex`) and `131 B` (`aoq_v3_golden.hex`)
   SHA-512 fixture digests.
2. Confirmed zero `.py` runtime files under `lib/` and zero non-allowlisted
   legacy-hash references (`0xE820`).
3. Checked cross-repo `768 B` parity readiness with
   `scripts/verify_cross_repo_byte_for_byte.sh`.
4. Captured a `B1` batched timing baseline in a clean `env -i` shell.
5. Observed the missing-directory Red Witness exit non-zero.

> **Honest standing:** Local replays verify deterministic wire/fixture parity
> only. Keep `ga_eligible = false`, `crypto_mode = "SHA-512-CHAIN-PHASE0"`, and
> `extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"` until 3-AZ Linux
> `netem`, physical FIPS 140-3 HSM, `BIS CCATS`, and `11n` evidence exist.

## What You Need

- A clean checkout of `~/smalt` (`REPO_ROOT=/Users/sac/smalt`).
- Pinned toolchain paths (avoid shadowing shims in default `PATH`):
  - **Erlang/OTP `29.2.1` (`erts-17.1.4`):** `/opt/homebrew/opt/erlang/bin/erl`
  - **Elixir:** `1.20.5-otp-29` paired with OTP `29.2.1`
  - **Python:** `/opt/homebrew/bin/python3.13 -I`
  - **Digests:** `shasum -a 512` only (full 128-hex lowercase `sha512:`)
- No Docker, no cloud credentials, no external network access.

## Step 1: Verify the `385 B` Fixture and Local Static Gates

Run `scripts/verify_v26_12_21_byte_for_byte.sh` inside a stripped `env -i`
environment. It validates:

1. `test/data/aoq_26_12_21_golden.hex` is exactly `385 B` with SHA-512:
   `baa319a81328c5b2cf49240221a294331723891db0ded9d6d8afb894aabb9e19037fb2370530a984d9bd8d076edb2c3d2c1ae1dedfd5f64a3ad72d1abd0aeea6`
2. `test/data/aoq_v3_golden.hex` is exactly `131 B` with SHA-512:
   `4d3078d23f73fdd4ae2e374b1f50345aceb364ba24f780388d44de5e76c9333b4accceffc4765489b0f8e26066221078b58ab50d94eae61d10571c695a4cc863`
3. Zero `.py` files exist under `lib/`.
4. All four checks in `scripts/verify_aoq_local_all.sh` pass.

```bash
cd /Users/sac/smalt
env -i \
  PATH="/opt/homebrew/bin:/usr/bin:/bin" \
  HOME="/Users/sac" \
  LC_ALL=C \
  bash scripts/verify_v26_12_21_byte_for_byte.sh
```

Expected trailing line:

```text
verify_v26_12_21_byte_for_byte: ALL CHECKS PASSED
```

## Step 2: Check Cross-Repo Parity (`385 B` + `768 B` Conservation)

Run the cross-repo verification script in the same hermetic `env -i` shell to
confirm the golden fixtures and required sibling repositories (`affidavit`,
`cgap`, `planlaw`, `graphlaw`, `ash_graphlaw`, `receipts`) are present for
`768 B` conservation checks (`0xE607` `ERR_PCCFV2_768B_CONSERVATION_MISMATCH`
in `~/sjira/rules/graphlaw/refusal_registry.toml`):

```bash
cd /Users/sac/smalt
env -i \
  PATH="/opt/homebrew/bin:/usr/bin:/bin" \
  HOME="/Users/sac" \
  LC_ALL=C \
  bash scripts/verify_cross_repo_byte_for_byte.sh
```

Expected trailing line:

```text
verify_cross_repo_byte_for_byte: ALL CHECKS PASSED
```

## Step 3: Record `B1` Batched Timing in `env -i`

To collect a reproducible local `B1` batched timing measurement without
polluting the repo or relying on ambient shell state, time a single hermetic
replay of `scripts/verify_aoq_local_all.sh`:

```bash
cd /Users/sac/smalt
/usr/bin/time -p env -i \
  PATH="/opt/homebrew/bin:/usr/bin:/bin" \
  HOME="/Users/sac" \
  LC_ALL=C \
  bash scripts/verify_aoq_local_all.sh
```

Look for:

- `real`, `user`, and `sys` seconds printed by `/usr/bin/time -p`.
- `verify_aoq_local_all: ALL GATES PASSED`.

When comparing runs across machines or commits, record the exact `git` HEAD,
OTP/Elixir versions, and `shasum -a 512` of both golden fixtures alongside the
timing output.

## Step 4: Verify the Red Witness Fails Closed

Every positive check in the court pairs with a Red Witness that must exit
non-zero. `scripts/verify_aoq_local_all.sh` runs the `0xE820` missing-directory
Red Witness automatically as step `[2/4]`, printing:

```text
verify_aoq_local_all PASS: aoq_no_blake3_gate.sh missing-dir RW exited 2
```

To invoke the gate directly, pass `--dir __nonexistent_aoq_rw__` to the
`0xE820` gate script inside `env -i` and confirm it exits with status `2`
(non-zero).

## Troubleshooting

- **Missing fixture or size mismatch:** Ensure you are running from
  `/Users/sac/smalt` with no local modifications to
  `test/data/aoq_26_12_21_golden.hex` (`385 B`) or
  `test/data/aoq_v3_golden.hex` (`131 B`).
- **Forbidden legacy-hash reference (`0xE820`):** Check the file path reported
  by the `0xE820` gate script. Only formal ban/refusal rule files and the gate
  script itself are allowlisted.
- **Shadowed Erlang/Elixir shims:** Always pass an explicit `PATH` under
  `env -i` so `/opt/homebrew/opt/erlang/bin/erl` (`29.2.1` / `erts-17.1.4`) is
  used instead of `.asdf` shims.
