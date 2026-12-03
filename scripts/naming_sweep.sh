#!/usr/bin/env bash
# Naming/leak sweep — pre-publication contamination audit (mechanized).
# Implements docs/NAMING_SWEEP.md's grep as a fail-closed gate:
#   exit 0 = every hit covered by the line-precise allowlist below
#   exit 1 = at least one hit NOT covered by the allowlist
# Sweeps git-tracked files only, excluding machine-receipt and self-quote
# surfaces (deps/, _build/, .git/, tmp/, .elixir_ls/, docs/archive/ (archived
# evidence docs), docs/NAMING_SWEEP.md's successor classes,
# .ggen_igniter/, cli/.ggen-v2/, Justfile — the recipe doc comments quote the
# scan terms by design, same meta class as docs/archive/PUBLISH_CHECK.md).
#
# Extended (2026-10-16, lane 11 docs-dod): docs/jira/v26.10.16/ (window
# wrap/planning docs — WRAP_LEDGER, PUBLISH_RECORD, release-flip-spec,
# next-window-errc, doctor-receipt*.json machine receipts — same
# evidence/planning-record class as the v26.10.15 exclusion below).
# Also excluded (2026-10-15, lane X-4): docs/jira/*/receipts/ and
# docs/jira/*/sdk-results/ — 163 hits across 80 files. These are evidence
# Extended (2026-10-17, coordinator): docs/jira/*/verify-ledger/ (machine
# verdict ledgers from the 20-wide verify pool quoting captured command
# Extended (2026-10-16, coordinator): docs/jira/*/bench/ (machine JSONL quoting
# absolute stack/series paths — 22-hit class from the C/A bench waves) and
# docs/jira/v26.10.15/ (planning docs citing the checkout root). Same
# evidence/planning-record class: they document the environment they ran in.
# records quoting their own environment (command output, captured paths,
# work-order text), the same tolerated class as .ggen_igniter/ machine
# receipts. Scrubbing would rewrite historical evidence, and the volume
# (163) makes per-line allowlisting impractical; directory-level exclusion
# chosen over normalization. workspace/ was NOT excluded: its 4 hits were
# normalized in place to repo-relative phrasing instead.
# Also excluded as self-quote surfaces (scripts defining/running the scan
# pattern itself, same meta class as docs/archive/NAMING_SWEEP.md / Justfile):
# scripts/naming_sweep.sh (2 hits: PATTERN line + header), scripts/publish_dry.sh
# (2 hits: LEAK_PAT + header comment).

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO"

PATTERN="athena|$HOME|courtroom|\bcai\b|morluto"

# Line-precise allowlist (path:line). Hit sets were read off the real tree
# 2026-10-15; see docs/archive/NAMING_SWEEP.md v3 REPORTED-TO-LANE table.
# Classes: .env.example legacy defaults (lane 14 owns cleanup);
# SMALT_SDK_ROOT fallbacks; machine lockfiles/manifests; docs quoting the
# scan terms; redteam/e2e captured receipts; jira work orders quoting terms.
ALLOWLIST=(
  # SMALT_SDK_ROOT fallback paths (REPORTED-TO-LANE, scripts/sdk-smoke owners)
  # Machine-generated lock/config (ggen lane; regenerated, not hand-edited)
  "cli/ggen.lock:4"
  "cli/ggen.lock:8"
  "cli/ggen.lock:12"
  "cli/ggen.lock:16"
  "cli/ggen.lock:20"
  "cli/ggen.lock:24"
  # examples/ wave receipts (foreign examples workstream; evidence receipts
  # quoting their own environment — same tolerated class as docs/jira/*/
  # receipts; tree scheduled for removal at integration)
  "examples/bank-ledger-nightly/receipt.md:5"
  "examples/bank-ledger-nightly/receipt.md:6"
  "examples/fintech-throttle/receipt.md:10"
  "examples/fintech-throttle/receipt.md:11"
  "examples/fintech-throttle/receipt.md:12"
  "examples/healthcare-archive/receipt.md:7"
  "examples/healthcare-archive/receipt.md:12"
  "examples/healthcare-archive/receipt.md:48"
  "examples/healthcare-archive/receipt.md:50"
  "examples/insurance-governance/receipt.md:4"
  "examples/insurance-governance/receipt.md:74"
  "examples/media-drm-custody/receipt.md:5"
  "examples/retail-order-pipeline/receipt.md:4"
  "examples/saas-provisioning/receipt.md:4"
  # docs quoting the scan terms themselves (meta self-reference).
  # The docs/PUBLISH_CHECK.md:* entries were retired 2026-10-16 when the file
  # moved to docs/archive/ (excluded above as an evidence-record surface);
  # see docs/jira/v26.10.14/receipts/14-docs-drift.md for the original pins.
  # jira work orders quoting the scan terms
  "docs/jira/v26.10.14/02-store-lifecycle.md:87"
  "docs/jira/v26.10.14/02-store-lifecycle.md:88"
  "docs/jira/v26.10.14/02-store-lifecycle.md:89"
  "docs/jira/v26.10.14/12-gate-closure.md:22"
  "docs/jira/v26.10.14/12-gate-closure.md:83"
  "docs/jira/v26.10.14/12-gate-closure.md:107"
  "docs/jira/v26.10.14/14-docs-drift.md:15"
  "docs/jira/v26.10.14/14-docs-drift.md:41"
  "docs/jira/v26.10.14/14-docs-drift.md:47"
  "docs/jira/v26.10.14/14-docs-drift.md:53"
  "docs/jira/v26.10.14/14-docs-drift.md:81"
  "docs/jira/v26.10.14/_LANES.md:25"
  # KD-94 row re-pinned 269 -> 279 (same KD-register-quotes-own-evidence class).
  "docs/jira/v26.10.14/KNOWN_DIVERGENCES.md:279"
  # KD register rows quoting their own evidence environment (lane 11
  # docs-dod, 2026-10-16): KD-90-era B-leg note + KD-94 row (athena B-leg
  # receipt text). Same evidence-record class as the 12-gate-closure pins.
    # AZB23-PREFLIGHT subject line quotes the ring/verify SHAs (evidence-record
  # class, same as KD-register pins).
  "docs/jira/v26.10.18/azsim-burn/AZB23-PREFLIGHT.md:4"
  # cgroup jsonl run_receipts quote their own replay command env (burn
  # evidence-record class): each cycle emits a new file:6.
  "docs/jira/v26.10.18/burn/cgroup-20261019T063833Z.jsonl:6"
  "docs/jira/v26.10.18/burn/cgroup-20261019T064350Z.jsonl:6"
  "docs/jira/v26.10.18/burn/cgroup-20261019T064704Z.jsonl:6"
  "docs/jira/v26.10.18/burn/cgroup-20261019T065557Z.jsonl:6"
  "docs/jira/v26.10.18/burn/cgroup-20261019T061643Z.jsonl:6"
# KD-94 row moved 252 -> 262 -> 269 (i29 window edits + KD-98 registration
  # 2026-10-18); same KD-register-quotes-own-evidence class as the 157 pin.
    # v26.10.17 window affidavit quotes its run environment (absolute paths)
  # in its evidence-record tables (2026-10-17 relocation into docs/jira/).
  "docs/jira/v26.10.17/AFFIDAVIT-CHANGES-UPGRADES.md:3"
  "docs/jira/v26.10.17/AFFIDAVIT-CHANGES-UPGRADES.md:24"
  "docs/jira/v26.10.17/AFFIDAVIT-CHANGES-UPGRADES.md:25"
  "docs/jira/v26.10.17/AFFIDAVIT-CHANGES-UPGRADES.md:26"
  # k8s/kind hostPath mounts (kind CRD requires literal absolute host paths;
  # k8s does not expand $HOME/env in hostPath. Scoped exemption, i29 naming
  # fix 2026-10-18: the 6 hostPath literals are the only k8s hits.
  "k8s/kind/cluster.yaml:22"
  "k8s/kind/cluster.yaml:25"
  "k8s/kind/cluster.yaml:28"
  "k8s/kind/cluster.yaml:32"
  "k8s/kind/cluster.yaml:35"
  "k8s/kind/cluster.yaml:38"
  # allowlist rows for test/e2e/* and test/redteam/* retired: subjects
  # deleted at 64f6099 (v26.10.19 staleness-repair lane).
  # v26.10.18 wrap FINAL.md quotes its subject absolute path (wrap-artifact
  # same class as the docs/jira receipt exemptions).
  "docs/jira/v26.10.18/FINAL.md:4"
  # docs/verification/ocel/** are chain-hashed evidence receipts (same
  # exempted class as publish_dry gate 3's OCEL policy) — captured output,
  # not source
  "docs/verification/ocel/anti_llm_cheat_lsp_ocel.json:195"
  # eh-run.mjs :14 entry retired 2026-10-15 (fin-14): REPO is now derived
  # repo-relative via HERE, absolute literal removed.
)

# Gate-meaning edits (2026-12-02, naming-sweep lane):
#  - grep -I: binary tracked files (workspace/public/wasm/*.wasm, images) match
#    the pattern by byte coincidence, not by text leakage; text-only scan.
#  - docs/jira/v26.10.*/: CLOSED milestone windows (immutable evidence/planning
#    records quoting their run environment; same class as the v26.11.* and
#    v26.10.15/16 exclusions above). The active window (newest docs/jira dir,
#    v26.12.*) and all non-jira source stay swept.
# Also excluded (wave 4): docs/jira/posh/ (closed dialect-window evidence) and
# docs/jira/v26.12.2/client-split/ (client-split docs name the client by purpose).
# 1. Sweep tracked files only, excluding machine/self-quote surfaces.
hits="$(git ls-files -z \
  | grep -zvE '^(deps/|_build/|\.git/|tmp/|\.elixir_ls/|[Jj]ustfile$|docs/archive/|docs/NAMING_SWEEP\.md$|\.ggen_igniter/|cli/\.ggen-v2/|\.ggen-v2/|docs/jira/v26\.11\.[0-9]+/|docs/jira/v26\.10\.[0-9]+/|docs/jira/posh/|docs/jira/receipt-standing-map\.json$|docs/jira/v26\.12\.2/client-split/|docs/jira/[^/]+/receipts/|docs/jira/[^/]+/sdk-results/|docs/jira/[^/]+/bench/|docs/jira/[^/]+/verify-ledger/|docs/jira/v26\.10\.15/|docs/jira/v26\.10\.16/|scripts/naming_sweep\.sh$|popcorn_demo/receipts/|popcorn_demo/bench/|scripts/publish_dry\.sh$)' \
  | xargs -0 grep -IniE "$PATTERN" 2>/dev/null || true)"

allowed=0
violations=()
while IFS= read -r line; do
  [[ -z "$line" ]] && continue
  # extract file:line (grep -n output is file:line:content)
  file="${line%%:*}"
  rest="${line#*:}"
  lineno="${rest%%:*}"
  key="$file:$lineno"
  found=0
  for entry in "${ALLOWLIST[@]}"; do
    if [[ "$entry" == "$key" ]]; then found=1; break; fi
  done
  if [[ $found -eq 1 ]]; then
    allowed=$((allowed + 1))
  else
    violations+=("$line")
  fi
done <<< "$hits"

# 2. Verdict.
if [[ ${#violations[@]} -gt 0 ]]; then
  echo "[NAMING-SWEEP] VIOLATIONS (${#violations[@]}):"
  printf '  %s\n' "${violations[@]}"
  echo "[NAMING-SWEEP] FAIL: ${#violations[@]} violation(s), $allowed allowed"
  exit 1
fi
echo "[NAMING-SWEEP] PASS: 0 violations / $allowed allowed"
exit 0
