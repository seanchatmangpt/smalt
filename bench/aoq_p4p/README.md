# AOQ P4P Benchmark Replay

Hermetic single-command replay for the AOQ P4P benchmark suite in `smalt`.

## Usage

```bash
bash bench/aoq_p4p/reproduce.sh
```

Dry-run (tool version and Git SHA check only):

```bash
AOQ_P4P_DRY_RUN=1 bash bench/aoq_p4p/reproduce.sh
```

Override HEAD drift warning when replaying on a descendant commit:

```bash
AOQ_P4P_ALLOW_HEAD_DRIFT=1 bash bench/aoq_p4p/reproduce.sh
```

## Pinned Environment

`reproduce.sh` runs under `env -i PATH=/usr/bin:/bin LANG=C LC_ALL=C ELAN_HOME=/Users/sac/.elan` and pins:

- Git SHA: `be036aad19ffb08d0ddf2b8d6685543032ed8b6c`
- Python: `/opt/homebrew/bin/python3.13 -I` (`Python 3.13.11`)
- Lean / Lake: `/Users/sac/.elan/toolchains/leanprover--lean4---v4.36.0/bin/{lean,lake}` (`4.36.0`)
- Graphlaw CLI: `/Users/sac/.local/bin/glaw` (`cli 26.9.1`)

## `0x0404` OCEL 2.0 Cost-Receipt Hook

Benchmark cost receipts emit under hook code `0x0404` as OCEL 2.0 records with **`DCAT = false`**. Do not emit DCAT catalog wrappers for `0x0404` cost receipts in this suite; downstream receipt consumers expect raw OCEL 2.0 cost-receipt payloads.
