# Archive Pointer: `aoq_v3_golden.hex`

`test/data/aoq_v3_golden.hex` is **retained in place** (not moved to `test/data/archive/`) because live tests and a sealed receipt reference the original path:

- `test/courts/aoq_cross_repo_court.exs:28` (`@golden_path "test/data/aoq_v3_golden.hex"`)
- `test/courts/aoq_framing_court.exs:27` (`@golden_path "test/data/aoq_v3_golden.hex"`)
- `docs/jira/v26.11.6/receipts/r1i-aoq-v3-repositioning.md:57`
- `docs/jira/v26.11.6/CSCT_CONFORMANCE.md:30`

Recorded by Lane W07 (`v26.12.21`).
