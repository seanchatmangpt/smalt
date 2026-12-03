# ATHENA_DIRTY_TRIAGE

Standing: PARTIAL

Subject: dirty tree of the client frontend-migration checkout (`/Users/sac/cai/Athena-Frontend-AZ-Migration`),
observed 2026-12-02 read-only (`git status --short`, `git diff -U0`, `find -mmin -15`).
Totals: 237 entries = 39 modified (M) + 198 deleted (D); 0 untracked.

## Live-writer signal

`find . -mmin -15` (excluding `.git`, `node_modules`) returned 137 files, including tracked-modified
files (`scripts/*`, `substrate/*`, `backend/src/config.mjs`, `tests/infra/lib.mjs`), generated
output (`frontend/tsconfig.tsbuildinfo`, `frontend/e2e/.report-smalt/index.html`,
`receipts/live-gates-latest.md`) and docs/workflow files. A writer was active within the last 15
minutes. Re-run `git status --short | md5` twice a minute apart before staging; stage only after the
set is stable. Generated files above are not commit candidates.

## Groups

| Group | Files | Notes |
|---|---|---|
| G1 test-results deletions | 198 D under `apps/web/test-results/` | Tracked Playwright artifacts; path is now in `.gitignore` (`test-results/`). Deletion is lawful untrack cleanup. |
| G2 api | `apps/api/src/{case-lifecycle.test.ts,case-routes.ts,cosmos-client.ts}`, `apps/api/test/amlaw100/events-router-smalt.test.ts` | cosmos-client touched in last 15 min. |
| G3 backend | `backend/package.json`, `backend/src/{config.mjs,data/blob/bearer.mjs,graph/pim.mjs,http/redact.mjs,jobs/http.mjs,jobs/worker.mjs,session/redis-entra.mjs,session/resp.mjs}` | config.mjs, package.json recent. |
| G4 frontend | `frontend/app/judge/cases/[caseId]/page.tsx`, `frontend/components/Auth/SignInButton.tsx`, `frontend/e2e/smalt/support/{seed,session}.ts`, `apps/web/e2e/documents.stack.ts` | SignInButton recent. |
| G5 scripts/infra | `scripts/{check.ps1,convention_gates.sh,dry_run_publish.sh,shim-court-identity.sh,smalt_boot.sh}`, `tests/infra/lib.mjs` | All recent. |
| G6 substrate | `substrate/lib/smalt/**` (11 `.ex`), `substrate/test/cosmos_group_by_test.exs`, `substrate/KNOWN_DIVERGENCES.md`, `substrate/VENDORED_FROM.md` | Vendored smalt copy; KD and VENDORED_FROM recent. |
| G7 receipts | `receipts/INDEX.md` | Generated; recent. Regenerate, do not hand-commit mid-flight. |

Not in the status list but recently written (untracked-or-ignored or new): `docs/azure-stack/SMALT-RESWITCH.md`,
`docs/azure-stack/SMALT-PIN.md`, `.github/workflows/smalt-pin-gate.yml`. Absent from `git status --short`,
so they are either already tracked and unchanged in content or ignored; UNVERIFIED which.

## Secret and path scan

Scan: `git diff -U0` (added lines, excluding G1) grepped for `/Users/sac`, secret, password, api key,
token, private-key headers, `AKIA`, `sk-`.

- `/Users/sac` in added lines: 0 hits.
- Private-key, AKIA, sk- literals: 0 hits.
- Keyword hits are code identifiers or redaction regexes, not values: `TOKEN_REFRESH_WINDOW_MS`,
  credential caches (`cosmos-client.ts`), `SESSION_PASSWORD_IDLE_MS` (`config.mjs`), redaction
  patterns (`redact.mjs`), `SMALT_IMDS_ENDPOINT` URL template (`smalt_boot.sh`).
- Residual risk: scan is keyword-based; a high-entropy literal without those keywords would pass.
  UNVERIFIED for that class. G1 trace/network blobs were not scanned (deletions only; the removed
  content stays in history regardless).

## Commit-safe path groups

Run inside the client checkout, after the tree is stable. Coordinator owns commits.

```bash
cd /Users/sac/cai/Athena-Frontend-AZ-Migration

# C1: untrack stale test artifacts (deletions only)
git add -u -- apps/web/test-results

# C2: api
git add apps/api/src/case-lifecycle.test.ts apps/api/src/case-routes.ts \
  apps/api/src/cosmos-client.ts apps/api/test/amlaw100/events-router-smalt.test.ts

# C3: backend
git add backend/package.json backend/src/config.mjs backend/src/data/blob/bearer.mjs \
  backend/src/graph/pim.mjs backend/src/http/redact.mjs backend/src/jobs/http.mjs \
  backend/src/jobs/worker.mjs backend/src/session/redis-entra.mjs backend/src/session/resp.mjs

# C4: frontend + e2e
git add "frontend/app/judge/cases/[caseId]/page.tsx" frontend/components/Auth/SignInButton.tsx \
  frontend/e2e/smalt/support/seed.ts frontend/e2e/smalt/support/session.ts apps/web/e2e/documents.stack.ts

# C5: scripts + infra
git add scripts/check.ps1 scripts/convention_gates.sh scripts/dry_run_publish.sh \
  scripts/shim-court-identity.sh scripts/smalt_boot.sh tests/infra/lib.mjs

# C6: substrate
git add substrate/lib/smalt substrate/test/cosmos_group_by_test.exs \
  substrate/KNOWN_DIVERGENCES.md substrate/VENDORED_FROM.md
```

Hold back: `receipts/INDEX.md` (generated; regenerate first), `frontend/tsconfig.tsbuildinfo`,
`frontend/e2e/.report-smalt/` (build/report output, do not add).

Order: C1 first (independent), then C6 (substrate) before C2-C5 consumers. Never `git add -A` here.

## UNVERIFIED

- Whether the three recent docs/workflow files are tracked and clean.
- Content-level review of diffs beyond the keyword scan; no tests or builds were run.
- Whether the live writer finishes further edits to C2-C6 files after this snapshot.

## See Also

`scripts/naming_sweep.sh`
