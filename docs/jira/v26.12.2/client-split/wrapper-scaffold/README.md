# Client Wrapper Scaffold

Standing: UNVERIFIED

Scaffold for the consumer-owned repo that receives the MOVE class from smalt. Nothing here has
been executed. Wrapper repo choice is pending.

## Layout

- `mix.exs` - git dependency on smalt pinned by full SHA (`<SHA>` placeholder).
- `justfile` - imports `justfile.d/*.just` modules moved from smalt.
- `justfile.d/56-courtroom.just` - placeholder for the moved module.
- `MOVE_LIST.txt` - file list derived from `MOVE_MANIFEST.md` (MOVE class).
- `BRANDING.md` - naming placeholders.

## Steps

1. Pick the repo, fill `BRANDING.md`, set `<SHA>` in `mix.exs`.
2. Copy each path in `MOVE_LIST.txt` from smalt at that SHA (`git show`/archive).
3. Resolve the blockers in `MOVE_MANIFEST.md` in smalt before deleting anything there.
4. Gate in smalt after the move: `just docs-dod-check`, `just naming-sweep`,
   `just invariant-gates`, each exit 0 with output in the closing receipt.

## See Also

`../MOVE_MANIFEST.md` - `../GAP_CLOSURE_PLAN.md`
