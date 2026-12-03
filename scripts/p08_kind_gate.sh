#!/usr/bin/env bash
# p08_kind_gate.sh — the v26.10.30 milestone gate, one command.
# Boots/verifies the in-cluster topology (the kind court, 9/9 flow),
# then runs every P-wave scenario court, then emits the manufacturing
# receipt. Exit 0 only when every leg is green.
set -uo pipefail
export PATH="$HOME/.asdf/shims:$PATH"
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/config}"
cd /Users/sac/smalt
if [ ! -x scripts/courtroom_kind_court.sh ] || [ ! -f k8s/r30-driver.yaml ] \
  || [ -z "${COURTROOM_CONSUMER:-}" ]; then
  echo "[SKIP] consumer court absent (client wrapper not checked out)" >&2
  exit 3
fi
if command -v timeout >/dev/null 2>&1; then
  TO=timeout
elif command -v gtimeout >/dev/null 2>&1; then
  TO=gtimeout
else
  echo "SUBJECT_MISSING: neither 'timeout' nor 'gtimeout' on PATH; install coreutils (brew install coreutils)" >&2
  exit 2
fi
# Per-run log dir: the receipt globs only this run's logs.
LOGDIR="/tmp/p08-gate/run-$(date +%Y%m%dT%H%M%S)-$$"
mkdir -p "$LOGDIR"
SUMMARY="$LOGDIR/summary.tsv"
: > "$SUMMARY"
START=$(date +%s)

stage() {
  local name="$1"; shift; shift
  echo "== [P08-GATE] $name $(date +%H:%M:%S)"
  "$@" >"$LOGDIR/$name.log" 2>&1
  local rc=$?
  printf '%s\t%s\n' "$name" "$rc" >>"$SUMMARY"
  echo "== [P08-GATE] $name rc=$rc"
}

stage kind_court_9x9 -- bash scripts/courtroom_kind_court.sh

# The driver pod carries the browser scenarios.
run_driver_retry() {
  run_driver "$@" && return 0
  echo "== [P08-GATE] retry $*"
  run_driver "$@"
}

run_driver() {
  kubectl --context kind-smalt -n smalt delete pod r30-driver --force --grace-period=0 >/dev/null 2>&1
  kubectl --context kind-smalt apply -f k8s/r30-driver.yaml >/dev/null
  kubectl --context kind-smalt -n smalt wait --for=condition=Ready pod/r30-driver --timeout=180s >/dev/null 2>&1
  # outer bound must exceed the in-pod per-scenario timeout ($1) + margin
  "$TO" "$(( $1 + 30 ))" kubectl --context kind-smalt -n smalt exec r30-driver -- sh -c "cd /court && timeout $1 node $2 2>&1"
}

READY_JS="$LOGDIR/readiness.js"
cat >"$READY_JS" <<'JSEOF'
const http = require("http");
const get = (u) => new Promise(r => { const q = http.get(u, x => { x.resume(); x.on("end", () => r(x.statusCode)); }); q.on("error", () => r(0)); q.setTimeout(4000, () => { q.destroy(); r(0); }); });
(async () => { const a = await get("http://localhost:3000/api/health"); const b = await get("http://localhost:9446/organizations/.well-known/openid-configuration"); console.log(a, b); process.exit(a === 200 && b === 200 ? 0 : 1); })();
JSEOF

readiness_probe() {
  local i
  for i in $(seq 1 90); do
    # JS goes over stdin; node output/errors stay in the stage log.
    if "$TO" 20 kubectl --context kind-smalt -n smalt exec -i r30-driver -- node - <"$READY_JS"; then
      return 0
    fi
    sleep 5
  done
  echo "readiness probe never passed (timeout)" >&2
  return 1
}

stage readiness -- "$TO" 600 bash -c "$(declare -f readiness_probe); TO='$TO'; READY_JS='$READY_JS'; readiness_probe"

stage p01_browser_saml -- run_driver 300 p01.mjs
stage p02_slo_roundtrip -- run_driver_retry 300 p02.mjs
stage p03_browser_oidc -- run_driver_retry 300 p03.mjs
stage p04_concurrency -- run_driver 330 p04.mjs
stage p05_tenant_fence -- bash scripts/p05_fence_browser.sh
stage p06_ingress_parity -- bash scripts/p06_ingress_court.sh

# Stale driver pods from earlier legs must not leak.
stage cleanup_driver -- kubectl --context kind-smalt -n smalt delete pod r30-driver --force --grace-period=0

END=$(date +%s)
PASS=$(awk -F'\t' '$2==0' "$SUMMARY" | wc -l | tr -d ' ')
TOTAL=$(wc -l <"$SUMMARY" | tr -d ' ')
VERDICT=ALIVE
[ "$PASS" -eq "$TOTAL" ] || VERDICT=PARTIAL_ALIVE

{
  echo "# r-p08-kind-gate — one-command milestone gate run"
  echo
  echo "- date: $(date -u +%FT%TZ) · wall: $((END - START))s · verdict: **$VERDICT ($PASS/$TOTAL legs rc=0)**"
  echo
  echo "| leg | rc |"
  echo "|---|---|"
  while IFS=$'\t' read -r n rc; do echo "| $n | $rc |"; done <"$SUMMARY"
  echo
  echo "## Embedded evidence (leg log tails)"
  for f in "$LOGDIR"/*.log; do
    [ -f "$f" ] || continue
    echo "### $(basename "$f")"
    echo '```'
    grep -E 'COURT-VERDICT|FLOW-VERDICT|verdict|P0[1-6]-PASS|PASS \w|verdict: [0-9]' "$f" 2>/dev/null | tail -3
    echo '```'
  done
} > docs/jira/v26.10.30/receipts/r-p08-kind-gate-run.md
echo "== [P08-GATE] verdict: $VERDICT ($PASS/$TOTAL) — receipt r-p08-kind-gate-run.md"
[ "$VERDICT" = "ALIVE" ]
