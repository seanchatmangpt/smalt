#!/usr/bin/env bash
# bench/aoq_p4p/cloud/run_3az_netem.sh
# 3-AZ AWS c8g/c8gd tc-netem fault-injection and profile runner for aoq_p4p.
#
# Profiles:
#   P0      clean LAN (no delay, no loss)
#   P1      3-AZ WAN (1-3 ms delay, 0-0.5% loss)
#   P2-2    lossy edge 2% (50 ms delay, 2% loss)
#   P2-5    lossy edge 5% (75 ms delay, 5% loss)
#   P2-10   lossy edge 10% (100 ms delay, 10% loss)
#   F1      single-AZ loss (100% drop on AZ-c interface/subnet)
#   F2b     asymmetric dual-AZ partition (AZ-b <-> AZ-c 100% drop)
#
# Usage:
#   DRY_RUN=1 ./run_3az_netem.sh <profile> [iface]
#   IFACE=ens5 AZ_SUBNET_B=10.0.2.0/24 AZ_SUBNET_C=10.0.3.0/24 ./run_3az_netem.sh P1

set -euo pipefail

PROFILE="${1:-P0}"
IFACE="${2:-${IFACE:-ens5}}"
DRY_RUN="${DRY_RUN:-1}"
INSTANCE_CLASS="${INSTANCE_CLASS:-c8g.4xlarge,c8gd.4xlarge}"
AWS_REGION="${AWS_REGION:-us-east-1}"
AZS="${AZS:-${AWS_REGION}a,${AWS_REGION}b,${AWS_REGION}c}"
AZ_SUBNET_B="${AZ_SUBNET_B:-10.0.2.0/24}"
AZ_SUBNET_C="${AZ_SUBNET_C:-10.0.3.0/24}"

log() {
  printf '[run_3az_netem] %s\n' "$*"
}

run_cmd() {
  if [[ "$DRY_RUN" == "1" ]]; then
    printf 'DRY_RUN: %s\n' "$*"
  else
    "$@"
  fi
}

clear_qdisc() {
  run_cmd tc qdisc del dev "$IFACE" root 2>/dev/null || true
}

apply_netem() {
  local delay="$1"
  local jitter="$2"
  local loss="$3"
  clear_qdisc
  run_cmd tc qdisc add dev "$IFACE" root netem delay "$delay" "$jitter" distribution normal loss "$loss"
}

apply_az_drop() {
  local subnet="$1"
  clear_qdisc
  run_cmd tc qdisc add dev "$IFACE" root handle 1: prio
  run_cmd tc qdisc add dev "$IFACE" parent 1:3 handle 30: netem loss 100%
  run_cmd tc filter add dev "$IFACE" protocol ip parent 1:0 prio 3 u32 match ip dst "$subnet" flowid 1:3
}

log "profile=$PROFILE iface=$IFACE dry_run=$DRY_RUN region=$AWS_REGION azs=$AZS instances=$INSTANCE_CLASS"

case "$PROFILE" in
  P0)
    log "P0 clean LAN: clearing netem qdisc"
    clear_qdisc
    ;;
  P1)
    log "P1 3-AZ WAN: 2ms +/- 1ms (1-3 ms), 0.25% loss (0-0.5%)"
    apply_netem 2ms 1ms 0.25%
    ;;
  P2-2)
    log "P2 lossy edge (2%): 50ms +/- 10ms, 2% loss"
    apply_netem 50ms 10ms 2%
    ;;
  P2-5)
    log "P2 lossy edge (5%): 75ms +/- 15ms, 5% loss"
    apply_netem 75ms 15ms 5%
    ;;
  P2-10)
    log "P2 lossy edge (10%): 100ms +/- 20ms, 10% loss"
    apply_netem 100ms 20ms 10%
    ;;
  F1)
    log "F1 single-AZ loss: 100% drop to AZ-c ($AZ_SUBNET_C)"
    apply_az_drop "$AZ_SUBNET_C"
    ;;
  F2b)
    log "F2b asymmetric AZ partition: 100% drop to AZ-b ($AZ_SUBNET_B) and AZ-c ($AZ_SUBNET_C)"
    clear_qdisc
    run_cmd tc qdisc add dev "$IFACE" root handle 1: prio
    run_cmd tc qdisc add dev "$IFACE" parent 1:3 handle 30: netem loss 100%
    run_cmd tc filter add dev "$IFACE" protocol ip parent 1:0 prio 3 u32 match ip dst "$AZ_SUBNET_B" flowid 1:3
    run_cmd tc filter add dev "$IFACE" protocol ip parent 1:0 prio 3 u32 match ip dst "$AZ_SUBNET_C" flowid 1:3
    ;;
  *)
    log "ERROR: unknown profile '$PROFILE' (expected: P0|P1|P2-2|P2-5|P2-10|F1|F2b)"
    exit 2
    ;;
esac

log "done"
