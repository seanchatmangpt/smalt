# Run the NATO-Local Air-Gapped Replay (`env -i`)

This tutorial walks you through an offline, network-disconnected `env -i`
replay of the `~/smalt` AoQ v26.12.21 NATO-Local verification suite and the
receipt Red Witness self-test (`verify_nato_local_receipt.py --self-test`).

By the end of this tutorial you will have:

1. Verified the NATO-Local ARD/PRD, stratified IFR rules (`.n3`, `.dl`, `.sql`),
   and static `0xE820` / CalVer gates offline via `scripts/verify_nato_local_ard_prd.sh`.
2. Replayed the hermetic `env -i` local AoQ gate suite and byte-for-byte
   golden fixture checks (`385 B` and `131 B`, `0` `.py` files under `lib/`,
   plus the missing-directory Red Witness).
3. Verified `/Users/sac/receipts/v26.12.20/SMALT_AOQ_NATO_LOCAL_RECEIPT.toml`
   under `/opt/homebrew/bin/python3.13 -I`.
4. Executed `/Users/sac/receipts/v26.12.20/verify_nato_local_receipt.py --self-test`
   to confirm every receipt invariant fails closed under mutation.

> **Honest standing & boundary:** Authoritative commitments stop at hardware you
> physically own and can disconnect from the network
> (`scope_boundary = "OWNED_LOCAL_UNPLUGGABLE_ONLY"`). Keep
> `standing = "PARTIAL_ALIVE"`, `ga_eligible = false`,
> `crypto_mode = "SHA-512-CHAIN-PHASE0"`,
> `extraction_mode = "PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT"`, and
> `dcat_enabled = false`. See
> [SMALT_AOQ_NATO_LOCAL_EXCLUDED_ITEMS.md](../reference/SMALT_AOQ_NATO_LOCAL_EXCLUDED_ITEMS.md)
> for items excluded from local custody (`[EXCLUDED_NOT_POSSESSED]`).

## What You Need

- Local checkouts on disk: `/Users/sac/smalt` and `/Users/sac/receipts`.
- Network interfaces disconnected (or air-gapped): zero external network calls,
  cloud credentials, or Docker containers are required.
- Pinned toolchain paths used inside `env -i` (avoid ambient `.asdf` shims):
  - **Python (`tomllib`):** `/opt/homebrew/bin/python3.13 -I`
  - **Erlang/OTP `29.2.1` (`erts-17.1.4`) & Elixir `1.20.5-otp-29`:** `/opt/homebrew/opt/erlang/bin/erl`
  - **Digests:** `shasum -a 512` only (`sha512:` full 128 lowercase hex)

## Step 1: Disconnect the Network and Verify the NATO-Local ARD/PRD & IFR Rules

With Wi-Fi / Ethernet disconnected (or in an air-gapped host shell), run
`scripts/verify_nato_local_ard_prd.sh` inside `env -i`. It confirms that
[SMALT_AOQ_NATO_LOCAL_ARD_PRD_2026_12_21.md](../reference/SMALT_AOQ_NATO_LOCAL_ARD_PRD_2026_12_21.md)
and all three IFR rule files (`.n3`, `.dl`, `.sql`) exist and are non-empty,
then executes `scripts/aoq_no_blake3_gate.sh` and
`scripts/aoq_calver_antialias_gate.sh` in `env -i`:

```bash
cd /Users/sac/smalt
env -i \
  PATH="/opt/homebrew/bin:/usr/bin:/bin" \
  HOME="/Users/sac" \
  LC_ALL=C \
  bash scripts/verify_nato_local_ard_prd.sh
```

Expected output:

```text
PASS: verify_nato_local_ard_prd (prd=1, ifr_rules=3 [.n3,.dl,.sql], gates=2 [aoq_no_blake3_gate,aoq_calver_antialias_gate])
```

## Step 2: Run the Hermetic Local AoQ & Byte-for-Byte Suite

Run `scripts/verify_v26_12_21_byte_for_byte.sh` in `env -i`. It checks the
`385 B` (`test/data/aoq_26_12_21_golden.hex`) and `131 B`
(`test/data/aoq_v3_golden.hex`) SHA-512 fixture digests, confirms zero `.py`
files under `lib/`, and delegates to `scripts/verify_aoq_local_all.sh`
(which pairs `aoq_no_blake3_gate.sh` with a missing-directory Red Witness,
`aoq_calver_antialias_gate.sh`, and `aoq_egress_fence.sh`):

```bash
cd /Users/sac/smalt
env -i \
  PATH="/opt/homebrew/bin:/usr/bin:/bin" \
  HOME="/Users/sac" \
  LC_ALL=C \
  bash scripts/verify_v26_12_21_byte_for_byte.sh
```

Expected key lines:

```text
verify_aoq_local_all PASS: aoq_no_blake3_gate.sh missing-dir RW exited 2
...
verify_aoq_local_all: ALL GATES PASSED
verify_v26_12_21_byte_for_byte: ALL CHECKS PASSED
```

## Step 3: Verify the NATO-Local Receipt

Validate `/Users/sac/receipts/v26.12.20/SMALT_AOQ_NATO_LOCAL_RECEIPT.toml`
offline with `/opt/homebrew/bin/python3.13 -I` in `env -i`. The verifier
enforces non-empty valid TOML, presence of `[receipt_meta]`, absence of any
forged `projection_seal` table/key, `ga_eligible = false`,
`dcat_enabled = false`, `n_iid_8n = 299573226` (exact integer, not boolean),
and `scope_boundary = "OWNED_LOCAL_UNPLUGGABLE_ONLY"`:

```bash
env -i \
  PATH="/opt/homebrew/bin:/usr/bin:/bin" \
  HOME="/Users/sac" \
  LC_ALL=C \
  /opt/homebrew/bin/python3.13 -I /Users/sac/receipts/v26.12.20/verify_nato_local_receipt.py
```

Expected output:

```text
PASS: /Users/sac/receipts/v26.12.20/SMALT_AOQ_NATO_LOCAL_RECEIPT.toml
```

## Step 4: Prove Fail-Closed Rejection with `--self-test`

Run the paired Red Witness self-test mode. It mutates a baseline receipt in
memory across 11 negative cases (`missing_receipt_meta`, `top_forbidden_seal`,
`nested_forbidden_seal`, `ga_eligible_true`, `dcat_enabled_true`,
`n_iid_8n_drift`, `n_iid_8n_bool`, `scope_boundary_drift`,
`scope_boundary_missing`, `empty_toml`, `invalid_toml`) and verifies every
mutation is rejected:

```bash
env -i \
  PATH="/opt/homebrew/bin:/usr/bin:/bin" \
  HOME="/Users/sac" \
  LC_ALL=C \
  /opt/homebrew/bin/python3.13 -I /Users/sac/receipts/v26.12.20/verify_nato_local_receipt.py --self-test
```

Expected output starts with `PASS: self-test green baseline accepted`
followed by 11 `PASS: red witness <name> rejected (<N> violation(s))` lines
(one for each of the 11 mutations above) and exits `0`.

## Troubleshooting

- **`rg not on PATH` from `aoq_egress_fence.sh`:** Keep `/opt/homebrew/bin` in
  `PATH` inside `env -i` so `rg` resolves offline without ambient shell state.
- **Receipt check fails on `ga_eligible`, `dcat_enabled`, or `scope_boundary`:**
  Do not relax the receipt verifier; live receipts must retain
  `ga_eligible = false`, `dcat_enabled = false`, `n_iid_8n = 299573226`,
  `scope_boundary = "OWNED_LOCAL_UNPLUGGABLE_ONLY"`, and zero `projection_seal`
  keys.
- **Forbidden legacy-hash or alias hit (`0xE820` / `REQ-CALVER-04`):** Inspect
  the file reported by `aoq_no_blake3_gate.sh` or
  `aoq_calver_antialias_gate.sh`; never add new allowlist entries for active
  runtime code.
