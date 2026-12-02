#!/usr/bin/env bash
# scripts/shim_court/kafka_vs_aoq_court.sh — L59 shim court (non-vacuity).
#
# Protocol (scripts/shim_court/lib.sh with_shim): BASELINE (sha256) -> BEFORE
# (alloc fence holds) -> SHIM (per-op seeded lists:seq perturbation in BOTH
# legs' measured op paths, marker mandatory) -> AFTER (alloc fence MUST flip:
# probe verdict no longer PASS and AOQ bytes/op rises) -> RESTORE (sha256
# byte-exact, fail-closed).
#
# Subject: bench/kafka_vs_aoq_court.erl — the shim arms `lists:seq(1, 40)`
# inside kaf_send/2 and aoq_op/2 so every measured op allocates +640B
# process-heap and the <=128 B/op alloc fence must flip red. Runs the court's
# alloc-only face (alloc_mode/2 via tmp/l59_runner.exs L59_MODE=alloc).
#
# Flip signal on REAL STATE: the AOQ leg's tprof call_memory is GC-net
# heap-word-scoped and counts the shim exactly (witnessed 904.18 -> 1544.18).
# The KAF leg is GC-heavy and nets the same shim to ~0 (instrument-limited,
# GC-net, refc-blind) so it cannot serve as the flip signal.
#
# Run: just shim-court kafka_vs_aoq   (exit 0 = non-vacuous, 1 = FAIL,
#      3 = loud SKIP)
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$REPO/scripts/shim_court/lib.sh"
TARGET="$REPO/bench/kafka_vs_aoq_court.erl"
LOG="$REPO/tmp/l59-alloc-probe.log"
PROBE_TXT="$REPO/tmp/bench/l59-alloc-probe.txt"
BEFORE_BPF_FILE="$REPO/tmp/l59-before-aoq-bpf"
export REPO TARGET LOG PROBE_TXT BEFORE_BPF_FILE

command -v shasum >/dev/null 2>&1 || shim_court_skip "shasum not on PATH"
command -v mix >/dev/null 2>&1 || shim_court_skip "mix not on PATH"
mkdir -p "$REPO/tmp"

run_alloc() {
  rm -f "$PROBE_TXT"
  (
    cd "$REPO" || exit 1
    export PATH="$HOME/.asdf/installs/erlang/29.1.2/bin:$HOME/.asdf/installs/elixir/1.20.4-otp-29/bin:$PATH"
    erlc -o bench bench/kafka_vs_aoq_court.erl || exit 1
    L59_MODE=alloc MIX_ENV=test MIX_BUILD_ROOT=_build-lane59 \
      mix run --no-start --no-compile tmp/l59_runner.exs >"$LOG" 2>&1
  )
}

read_bpf() { awk -F'[= ]' '/^aoq_bpf=/{a=$2} END{print a}' "$PROBE_TXT"; }
export -f run_alloc read_bpf

# BEFORE witness: unshimmed probe exits 0, verdict PASS, AOQ bpf captured.
before_witness() {
  local rc=0
  run_alloc || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "BEFORE: alloc probe rc=$rc unshimmed" >&2
    tail -20 "$LOG" >&2 || true
    return 1
  fi
  grep -q "ALLOC PROBE PASS" "$LOG" || { echo "BEFORE: fence not holding unshimmed" >&2; return 1; }
  local b; b="$(read_bpf)"
  [ -n "$b" ] || { echo "BEFORE: aoq_bpf missing from $PROBE_TXT" >&2; return 1; }
  printf '%s\n' "$b" > "$BEFORE_BPF_FILE"
  echo "BEFORE: fence holds, aoq_bpf=$b"
}

# AFTER witness: shimmed probe must FAIL the fence (rc!=0 or verdict not PASS)
# and AOQ bpf must rise >= 400 B/op over BEFORE (shim adds 640).
after_witness() {
  local rc=0
  run_alloc || rc=$?
  local passed=0
  grep -q "ALLOC PROBE PASS" "$LOG" && passed=1
  if [ "$rc" -eq 0 ] && [ "$passed" -eq 1 ]; then
    echo "AFTER: fence still PASS under shim (rc=$rc) - VACUOUS GATE" >&2
    return 1
  fi
  local before after
  before="$(cat "$BEFORE_BPF_FILE")"
  after="$(read_bpf)"
  [ -n "$after" ] || { echo "AFTER: aoq_bpf missing (rc=$rc; probe may not have run)" >&2; tail -20 "$LOG" >&2 || true; return 1; }
  if awk -v b="$before" -v a="$after" 'BEGIN{exit !(a - b >= 400)}'; then
    echo "AFTER: fence flipped (rc=$rc), aoq_bpf $before -> $after"
    return 0
  fi
  echo "AFTER: fence failed (rc=$rc) but aoq_bpf $before -> $after rose < 400" >&2
  return 1
}
export -f before_witness after_witness

apply_shim() {
  python3 - "$TARGET" <<'PYEOF'
import sys
p = sys.argv[1]
s = open(p).read()
assert "SHIM-COURT" not in s, "SHIM already armed"
marker = " %% SHIM-COURT: seeded lists:seq perturbation (non-vacuity falsifier; a binary:copy shim is refc-constant and CANNOT flip the caller-side word fence - witnessed VACUOUS GATE this session)"
o1 = "    Batch = 'Elixir.Smalt.Messaging.Kafka.Records':encode_batch(\n              [#{key => nil, value => payload(), headers => []}]),"
n1 = "    _ = lists:seq(1, 40)," + marker + "\n" + o1
assert o1 in s, "kaf_send site not found"
s = s.replace(o1, n1)
o2 = "    FrameBin = iolist_to_binary(frame_iolist(atomics:get(Seq, 1))),"
n2 = "    _ = lists:seq(1, 40)," + marker + "\n" + o2
assert o2 in s, "aoq_op site not found"
s = s.replace(o2, n2)
open(p, "w").write(s)
PYEOF
}

CLEANED=0
rebuild_beam() {
  (
    cd "$REPO" && export PATH="$HOME/.asdf/installs/erlang/29.1.2/bin:$PATH" \
      && erlc -o bench bench/kafka_vs_aoq_court.erl
  )
}
# The shimmed beam is compiled into bench/ during AFTER; rebuild from the
# restored source on EVERY exit path so no shimmed artifact survives.
court_cleanup() {
  [ "$CLEANED" -eq 0 ] || return 0
  CLEANED=1
  rebuild_beam || echo "[FAIL:RESTORE] beam rebuild from restored source failed" >&2
  rm -f "$BEFORE_BPF_FILE" "$PROBE_TXT"
}
# Compose with lib.sh: with_shim re-arms `trap shim_court_trap EXIT` for the
# AFTER phase and clears it afterwards. Wrap that handler so the .erl restore
# runs first, then the beam rebuild.
eval "lib_$(declare -f shim_court_trap)"
shim_court_trap() { lib_shim_court_trap; court_cleanup; }
trap court_cleanup EXIT

rc=0
with_shim "$TARGET" "before_witness" "after_witness" || rc=$?

if ! rebuild_beam; then
  echo "[FAIL:RESTORE] beam rebuild from restored source failed" >&2
  [ "$rc" -eq 0 ] && rc=1
fi
CLEANED=1
rm -f "$BEFORE_BPF_FILE" "$PROBE_TXT"

if [ "$rc" -ne 0 ]; then
  exit "$rc"
fi
echo "[kafka-vs-aoq] SHIM COURT PASS: fence flipped under shim, non-vacuous"
