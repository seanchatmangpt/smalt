# KD Standings

Standing: PARTIAL

Point-in-time count of `docs/jira/v26.10.14/KNOWN_DIVERGENCES.md` rows by status class
(GAP-041). The register table is ground truth; this file is a derived census that
`test/kd_standings_test.exs` re-derives from the register and fails on drift, so a stale
count cannot sit here silently. The pointer files' "94 rows" is stale: the table carries
211 `KD-*` rows (ids are not contiguous; GCP/AWS/ARCUS/TWILIO families use
`KD-GCP-nn`, `KD-AWS-nn`, `KD-ARCUS-nn`, `KD-TWILIO-nn`, `KD-SQ2`).

## Method

A row is a line beginning `| KD-`. Its status is the last table cell; its class is the
leading upper-case token of that cell (`CLOSED-SIMULATED (shim landed, ...)` is
`CLOSED-SIMULATED`). A status whose leading token is not in the closed class list below
counts as `OTHER` (malformed, lowercase, or a new unregistered class) and is never folded
into a known class. Counts were taken by line-regex over the register on 2026-12-11 and
are UNVERIFIED until `mix test test/kd_standings_test.exs` has run against them.

## Counts

Total KD rows: 211

| class | count |
|---|---|
| CLOSED-SIMULATED | 91 |
| CLOSED-WITH-RECEIPT | 36 |
| CLOSED-WITH-EVIDENCE | 35 |
| CLOSED-OBSOLETE | 12 |
| CLOSED | 2 |
| OPEN | 24 |
| PINION | 2 |
| ENVIRONMENT-PINION | 1 |
| UNSUPPORTED-BY-COST | 1 |
| OTHER | 7 |

Reading notes. `OPEN` splits into 19 bare `OPEN` rows and 5 typed dispositions (`OPEN —
TYPED ...` or `OPEN (...)`). `CLOSED-WITH-EVIDENCE` is a class the register uses but the
CLAUDE.md vocabulary does not name. `OTHER` is 7 rows: 5 truncated `CLOSED-` statuses
(KD-18/19/20/21/49) + 2 non-vocabulary `PINION-WITNESSED` statuses (KD-159/160). The
census vocabulary (`@known` in `test/kd_standings_test.exs:18-19`) is the law; these rows
need register-side status repair as a follow-up registry item, not in this wave.

## OPEN rows needing a decision

Typed OPEN (disposition already typed; decision is whether the typing stands):

| id | surface | decision needed |
|---|---|---|
| KD-168 | CORE, MAA protocol face, measurement cross-binding gate | keep typed OPEN or close |
| KD-174 | CORE, Kafka legacy (0,10,0) message-set surface | keep typed OPEN or close |
| KD-177 | CORE, environment-gated hardware-anchored trust surfaces | confirm env-gated typing |
| KD-179 | CORE, sas_verifier `loopback_host?` inet_aton shorthand | accept as PINION or fix |
| KD-SQ2 | AWS, SQS query + JSON(1.0) faces | fix authored; receipt AS1.md UNVERIFIED, flip only after PASS |

Bare OPEN (no typed disposition; each needs close / accept / pinion / keep-open):

| id | dialect | surface |
|---|---|---|
| KD-GCP-01 | GCP | GCS buckets and objects (`lib/smalt/gcp/storage*`) |
| KD-GCP-02 | GCP | Secret Manager + KMS |
| KD-GCP-03 | GCP | Cloud Run v2 services, revisions, iam |
| KD-GCP-04 | GCP | Cloud Logging entries.list |
| KD-GCP-05 | GCP | all GCP cells `gcp:*` |
| KD-GCP-06 | GCP | fnox.io hosting surface |
| KD-AWS-01 | AWS | S3 (`Smalt.AWS.S3.Server`) |
| KD-AWS-02 | AWS | S3 + GCS signed URLs |
| KD-AWS-03 | AWS | all AWS S3/SigV4 cells |
| KD-ARCUS-01 | GCP | arcus gcp_emulator/sdlc HCL_UNSUPPORTED |
| KD-ARCUS-02 | GCP | arcus gcp_emulator/sdlc test failure |
| KD-TWILIO-01 | TWILIO | Lookup v2 sim_swap |
| KD-TWILIO-02 | TWILIO | TrustHub |
| KD-TWILIO-03 | TWILIO | A2P 10DLC |
| KD-TWILIO-04 | TWILIO | Voice media streams |
| KD-TWILIO-05 | TWILIO | sids PN/SM/CA/VA/VE |
| KD-TWILIO-06 | TWILIO | X-Twilio-Signature |
| KD-TWILIO-07 | TWILIO | fnox.io route law edge |
| KD-TWILIO-08 | TWILIO | all Twilio cells |

## See Also

`KNOWN_DIVERGENCES.md` (the register) · `scripts/kd_flip.py` (receipt-gated flips) ·
`test/kd_standings_test.exs` (drift fence)
