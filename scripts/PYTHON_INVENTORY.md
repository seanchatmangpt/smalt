# Python Inventory

Standing: UNVERIFIED

Python in smalt is tooling and tests, never runtime (GAP-041). The shipped runtime is
Elixir/Erlang (`lib/`, `src/`) packaged by `rel/`; it carries no Python import and bundles
no `.py` file.

## Classes

| class | where | role |
|---|---|---|
| tooling | `scripts/` | bench lanes, `kd_flip.py`, `receipt_index.py`, gate drivers |
| gates | `gates/` | invariant gates with negative-fixture contracts |
| SDK tests | `verification/py/` | real Azure Python SDK suites against the substrate |
| CLI | `smalt-cli/` | Python CLI + probe tests (two venvs: `.venv`, `.venv-cli`) |

About 300 tracked `*.py` files fall in these four classes (the figure is the operator
brief's; the gate prints a live per-directory count, which is the figure of record).

## Law enforced by `scripts/python_inventory_gate.sh`

1. Nothing under `lib/`, `src/` or `rel/` (nor `mix.exs`) imports or spawns Python:
   `Pythonx`, `erlport`, `pyrlang`, `System.cmd("python...")`, `{:spawn, "python..."}`,
   or a `{:pythonx, ...}` / `{:erlport, ...}` dep. Comments and strings that only mention
   the Python SDKs (the dialect-parity notes) do not match by design.
2. No `*.py` file is bundled under `rel/`.

`remediations.ex` carries operator-facing command strings such as
`python3 scripts/kd_flip.py --check`; those are advice text printed to a human, not an
import, and the gate does not match them.

## Gate contract

    scripts/python_inventory_gate.sh [ROOT]    # 0 pass / 1 violation / 2 usage
    scripts/python_inventory_gate.sh --self-test

`--self-test` is the Red Witness: it exits 0 only when the detector returns 1 on a scratch
tree with a planted `rel/bundled.py` and on a planted `Pythonx` call, and 0 on a clean
scratch tree. `test/python_inventory_gate_test.exs` runs both the real tree and the planted
scratch trees.

## See Also

`scripts/root_clutter_gate.sh` · `smalt-cli/GATES.md` · `CLAUDE.md` (Layout)
