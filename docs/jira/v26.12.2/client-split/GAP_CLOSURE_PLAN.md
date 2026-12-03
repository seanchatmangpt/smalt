# GAP_CLOSURE_PLAN

Standing: UNVERIFIED

Audit of the split between smalt (public) and the downstream consumer. Materialized from a
session audit; no item below has a closing receipt. Each closes only with a receipt carrying
sha == HEAD, the gate command, and its un-piped exit code. No new GAP tokens are minted here.

## Status (as of 2026-12-02)

Standing for every row stays UNVERIFIED until a closing receipt lands; the lines below record
landed commits and in-flight work only, not closure.

- Wave 1 landed in smalt as commit `8e9ff16a` ("client-split gap closure wave 1: fail-closed
  defaults, portable paths, neutralization"). Per-item closure still needs a receipt each
  (sha == HEAD, gate command, un-piped exit code); none is claimed here.
- Athena (consumer repo) landed commit `2450c55`. P0-5 and P0-6 stay open until the pin,
  latency gate and courts are re-read from the consumer repo and receipted.
- Wave 2 lanes, inferred from uncommitted working-tree edits at this date (lane names are not
  recorded on disk; the coordinator's dispatch list is authoritative):
  - secrets durability and refusal (`lib/smalt/secrets.ex`, `test/smalt/secrets_refusal_test.exs`,
    `k8s/README-secrets.md`)
  - k8s TLS front (`k8s/r30-tls-front.yaml`)
  - publish-dry module (`justfile.d/08-publish-dry.just`)
  - servengine_sim neutralization (`lib/smalt/servengine_sim/ai_elements/*`)
  - integration and Kafka test hardening (`test/integration/*`, `test/internal/kafka_*`,
    `test/smalt/data_plane/body_limit_test.exs`)
  - wrapper scaffold (`wrapper-scaffold/`)
  - plan-status (this file and `MOVE_MANIFEST.md`)
- Remaining backlog: every P1 and P2 item below, plus any P0 item lacking a closing receipt.
  The P1 move has not started.
- Pending decision: whether the consumer-owned wrapper repo is created and where it lives.
  `wrapper-scaffold/` is a draft only. The MOVE class in `MOVE_MANIFEST.md` does not execute
  until that decision is made and the listed blockers clear.

## P0 (blocks the split)

| # | Item | Locus | Close condition |
|---|---|---|---|
| P0-1 | `ash_graphlaw` is a path dep, which blocks git-dep consumers | `mix.exs:147` | consumer resolves smalt as a git dep with `mix deps.get` exit 0 |
| P0-2 | `wafer.ex` carries an absolute default path | `lib/smalt/fmam/wafer.ex` | default is relative or env-driven; grep for absolute home paths returns 0 |
| P0-3 | Kafka SASL defaults fail-open | `lib/smalt/messaging/kafka/sasl.ex` | default refuses unauthenticated; court proves refusal |
| P0-4 | SecretsManager Agent loses state on restart | `lib/smalt/aws/secretsmanager.ex` | durability test passes across a real restart |
| P0-5 | Consumer substrate vendor pin is stale (d22a1c80 vs smalt HEAD) | consumer repo vendor pin | pin equals the smalt SHA under test |
| P0-6 | Consumer lacks a smalt pin, a latency gate and courts | consumer repo | pin file, latency gate and courts present and green |

## P1 (split hygiene and hardening)

- Consumer-specific k8s manifests, courts and Terraform live in this public repo and must move
  to a consumer-owned repo (see `MOVE_MANIFEST.md`).
- The root `Justfile` import and the `p08_*` scripts are coupled to that material.
- `ggen.toml` and `cli/ggen.toml` carry absolute pack paths.
- posh fork drift between smalt and the consumer fork: go 1.23.4 vs 1.26.0; the kv7 dialect and
  the marketplace are missing in the fork.
- The TLS image mints a dev CA when no cert is mounted.
- `SSL_CERT_FILE` replaces the trust store instead of extending it.
- CORS default is `*`.
- No readiness probes in the manifests.
- Open items: V2611-460, V2611-461, V2611-486, V2611-487, V2611-1493, V2611-1492, V2611-1985,
  V2611-1714, V2611-2276, V2611-2244, V2611-2245, V2611-2820, V2611-2057.

## P2 (cleanup)

- SigV4 clock-skew court.
- `naming_sweep.sh` allowlist rebaseline after the move.
- Stale `_build-lane2` paths (run `just lane-clean`).

## Order

P0-1..P0-4 land in smalt first. P0-5 and P0-6 follow in the consumer repo. The P1 move follows
`MOVE_MANIFEST.md` only after its blockers are cleared.

## See Also

`MOVE_MANIFEST.md` · `docs/jira/v26.10.14/KNOWN_DIVERGENCES.md`
