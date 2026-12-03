# GUID Census

Standing: PARTIAL

Reproduction of the plan's "353 non-patterned GUIDs" figure over tracked text files.

## Method

```bash
git ls-files -z | xargs -0 grep -I -o -H -E \
  '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'
```

Result: 1111 matches, 419 unique (case-folded). "Patterned" = first 8 hex digits all
one character, or the whole GUID uses at most 2 distinct hex digits. Classification in Python
over the grep output.

## Counts

| Measure | Value |
|---|---|
| Non-patterned occurrences, all tracked files | 522 |
| Non-patterned unique, all tracked files | 376 |
| Non-patterned unique, docs/lib/test/scripts/posh only | 80 |
| Plan figure | 353 (not matched exactly; closest is 376 unique, tree-wide) |

The 353 figure is not reproduced exactly. The pattern definition and file scope probably
differ. Tree-wide unique (376) is the nearest figure. The prior audit's 248 in five dirs
used a looser pattern definition and does not match the 80 here.

## By top-level dir (non-patterned occurrences)

| Dir | Occurrences |
|---|---|
| popcorn_demo | 381 |
| docs | 70 |
| lib | 27 |
| test | 13 |
| posh | 8 |
| adapters | 7 |
| examples | 5 |
| parity | 5 |
| other (priv, smalt-cli, tests, third_party) | 6 |

## Top offenders

| Occ | File | Unique | Class |
|---|---|---|---|
| 320 | popcorn_demo/azurite-spike/rate-card.json | 251 | public Azure retail-price meter ids (_meta.source prices.azure.com); not tenant data |
| 20 | lib/smalt/servengine_sim/rpc_contract_probe.ex | 20 | synthetic fixtures (v7-style ids, 10000000-0000-7000-...) |
| 19 | popcorn_demo/azurite-spike/rate-card-egress.json | 4 | recorded data |
| 15 | popcorn_demo/azurite-spike/error-census.jsonl | 15 | recorded request ids |
| 14 | popcorn_demo/azurite-spike/scvd-azurite.jsonl | 14 | recorded request ids |
| 7 | docs/jira/v26.10.31/receipts/kd09-witness.md | 3 | receipt witness output |
| 6 | adapters/terraform-provider-smalt/.../arm_client_test.go | 1 | test fixture (one repeated id) |
| 6 | docs/jira/v26.10.20/receipts/cost4-migration-displacement.md | 6 | receipt output |
| 6 | docs/jira/v26.10.22/receipts/bkegskep-fence-audit.md | 6 | receipt output |
| 6 | popcorn_demo/azurite-spike/recorded/recordings/blob-roundtrip.json | 6 | recorded data |

## Verdict

- About 73% of non-patterned occurrences (381 of 522) sit in popcorn_demo/azurite-spike
  recorded artifacts. Classified as recordings and catalog data, not tenant identifiers, from
  head-of-file and sample inspection only.
- Remaining occurrences are receipts (emulator output), test fixtures and synthetic ids.
- Tenant classification of individual GUIDs is UNVERIFIED. No cross-check against known
  client tenant or subscription ids was run. That check would need the client id list,
  which is not in this lane.
- Cheapest exposure fix: exclude or untrack popcorn_demo/azurite-spike recordings. That
  would leave about 141 occurrences across the rest of the tree.

## UNVERIFIED

- Exact 353 figure not reproduced.
- Per-GUID tenant-realness unchecked beyond sampling.
- rate-card.json content inspected only by head and sample; its origin is not confirmed.
