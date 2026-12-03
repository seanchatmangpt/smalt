# Keypair Decision

Standing: PARTIAL

Subject: tracked ed25519 pair under
`docs/jira/v26.10.18/burn/test/fixtures/runtime_contracts/ggen/.ggen/keys/`
(`signing.key`, `verifying.key`; 65 bytes each = 64 hex chars + newline; contents differ).

## Findings

- Both halves present and tracked (`git ls-files` lists both). Added in commit
  c67de309 (HAVE engine components 1-2). Root `.gitignore` ignores `.ggen/`, so the
  files were force-added; the sibling `.ggen/keys/` dirs (repo root, `cli/`,
  `ggen-marketplace/packs/posh/`) carry a `.gitignore` and are NOT tracked.
- Generator: ggen writes the seed per checkout on `ggen sync`
  (in-tree `.gitignore` header). The pair was installed by the 2026-10-15 rotation
  (`docs/jira/v26.10.14/receipts/rotate-signing-key.md`: `openssl rand -hex 32` seed,
  public key derived with python `cryptography`).
- Verifier use: no code or test reads these paths. `grep` for `signing.key` /
  `verifying.key` finds only docs/receipts. `test/internal/armstrong_idiom_court_test.exs`
  mentions `runtime_contracts` (a typed bad_name test) but not the key files;
  `test/fixtures/runtime_contracts` no longer exists at the live path.
  `ROTATION-NOTE.md` there says the sibling `receipt.json` / `receipt-log.jsonl`
  chain is still signed by the RETIRED key, so the tracked pair does not verify it.
- `scripts/publish_dry.sh` greps the tarball for these filenames; the pair is
  outside the package.
- UNVERIFIED: whether the seed ever signed a non-fixture artifact; I did not run
  sign/verify. Treat the seed as exposed once pushed anywhere.

## Decision

Untrack both files (keep on disk), rotate the seed, retain history as-is
(commits immutable, no rewrite). Nothing consumes the pair, so removal is safe.

## Commands (coordinator/user; not run by this lane)

```bash
cd "$(git rev-parse --show-toplevel)"
K=docs/jira/v26.10.18/burn/test/fixtures/runtime_contracts/ggen/.ggen/keys

# 1. untrack, keep working copies
git rm --cached "$K/signing.key" "$K/verifying.key"

# 2. keep them out (root .gitignore already has .ggen/); add the per-dir guard
printf '# ggen writes the seed per checkout; never commit\n*\n!.gitignore\n' > "$K/.gitignore"
git add -f "$K/.gitignore"

# 3. rotate: new seed + derived public key
umask 077
openssl rand -hex 32 > "$K/signing.key"
python3 - "$K" <<'PY'
import sys
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives import serialization as s
d = sys.argv[1]
seed = bytes.fromhex(open(f"{d}/signing.key").read().strip())
pub = Ed25519PrivateKey.from_private_bytes(seed).public_key().public_bytes(
    s.Encoding.Raw, s.PublicFormat.Raw)
open(f"{d}/verifying.key", "w").write(pub.hex() + "\n")
PY

# 4. verify untracked + ignored
git ls-files "$K"                # expect only .gitignore
git status --short "$K"          # expect clean for the key files

# 5. commit
git commit -F /tmp/keypair-untrack-msg.txt
```

Rollback: `git restore --staged` the two paths before commit; `git revert <sha>` after.
Follow-up: record the rotation in a receipt carrying `sha == HEAD` and the sha256
prefix of the new seed only; update `EXPOSURE_AUDIT.md` open action.

## See Also

`EXPOSURE_AUDIT.md` · `GAP_CLOSURE_PLAN.md` · `docs/jira/v26.10.14/receipts/rotate-signing-key.md`
