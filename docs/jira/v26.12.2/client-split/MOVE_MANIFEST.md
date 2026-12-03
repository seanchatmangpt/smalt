# MOVE_MANIFEST

Standing: UNVERIFIED

Inventory of what moves from smalt to a consumer-owned repo, what stays, and what blocks the
move. Nothing has been moved; paths below are from the audit and need a re-read from disk
before execution.

## Status (as of 2026-12-02)

Still nothing moved. Wave 1 landed as `8e9ff16a` and Athena as `2450c55`; neither executed
this manifest. A draft wrapper scaffold exists in `wrapper-scaffold/` (with `MOVE_LIST.txt`).
Execution is gated on the pending wrapper-repo decision (existence and location) and the
blockers below. `k8s/r30-tls-front.yaml` has uncommitted edits from a wave 2 lane, so re-read
the MOVE paths from disk before executing.

## MOVE class (consumer-specific)

- `k8s/courtroom-api.yaml`
- `k8s/courtroom-smalt.yaml`
- `k8s/courtroom-web.yaml`
- `k8s/r30-*.yaml`
- `k8s/r30-driver-image/`
- `scripts/courtroom_*_court.sh`
- `scripts/r30-court.sh`
- `scripts/r30-mint_leaf.sh`
- `justfile.d/56-courtroom.just`
- `scripts/r18-deploy/*`

## LEAVE class

- `docs/jira` history (107 files) stays as the historical record.

## Blockers to moving

| Blocker | Resolution needed |
|---|---|
| Root `Justfile` import of the consumer-specific module | drop the import line with the module |
| `scripts/p08_*.sh` (`p08_harness.sh`, `p08_kind_gate.sh`) | move or decouple |
| `docs/jira/posh` readers: `posh_status.sh`, `posh_version.sh`, `posh_sla.sh`, `receipts_index.sh`, `compat_pin_check.py`, `must_not_migrate_gate.py`, `posh_invariant_gate.py`, `egress_plane_discriminator.sh`, `58-posh.just`, `61-tripwire.just` | repoint readers so they do not depend on moved paths |
| `naming_sweep.sh` line-precise allowlist | rebaseline after the move |
| `justfile.d/12-docs-dod.just` | docs-dod-check must still pass once moved receipt paths leave |

## Gate

After the move, `just docs-dod-check`, `just naming-sweep` and `just invariant-gates` must each
exit 0, with output embedded in the closing receipt.

## See Also

`GAP_CLOSURE_PLAN.md`
