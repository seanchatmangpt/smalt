#!/usr/bin/env python3
"""Generate, verify, and self-test the SHA-512 manifest for AoQ P4P Terraform files.

Pure Python 3.13 stdlib implementation using SHA-512 only (128 lowercase hex chars).
"""

from __future__ import annotations

import argparse
import hashlib
import hmac
import re
import sys
import tempfile
from pathlib import Path

MANIFEST_FILES: tuple[str, ...] = (
    "main.tf",
    "variables.tf",
    "versions.tf",
    "cloud_init_netem.sh.tftpl",
    "README.md",
    "DEPLOYMENT_NOTES.md",
)

MANIFEST_LINE_RE = re.compile(r"^([0-9a-f]{128})  ([^\s/\\]+)$")


def sha512_file(path: Path) -> str:
    """Return the 128-char lowercase hex SHA-512 digest of ``path``."""
    digest = hashlib.sha512()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            digest.update(chunk)
    return digest.hexdigest()


def generate_manifest_lines(base_dir: Path) -> list[str]:
    """Compute ``<sha512>  <filename>`` lines for all required Terraform files."""
    lines: list[str] = []
    missing: list[str] = []
    for name in MANIFEST_FILES:
        target = base_dir / name
        if not target.is_file():
            missing.append(name)
            continue
        lines.append(f"{sha512_file(target)}  {name}")
    if missing:
        raise FileNotFoundError(f"missing required manifest files: {', '.join(missing)}")
    return lines


def parse_manifest(manifest_path: Path) -> dict[str, str]:
    """Parse a SHA-512 manifest file fail-closed."""
    if not manifest_path.is_file():
        raise FileNotFoundError(f"manifest not found: {manifest_path}")
    entries: dict[str, str] = {}
    for lineno, raw in enumerate(manifest_path.read_text(encoding="utf-8").splitlines(), start=1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        match = MANIFEST_LINE_RE.match(raw)
        if not match:
            raise ValueError(f"invalid manifest entry at line {lineno}: {raw!r}")
        expected_digest, filename = match.group(1), match.group(2)
        if filename in (".", "..") or filename in entries:
            raise ValueError(f"invalid or duplicate filename at line {lineno}: {filename!r}")
        entries[filename] = expected_digest
    if not entries:
        raise ValueError(f"manifest is empty: {manifest_path}")
    return entries


def verify_manifest(base_dir: Path, manifest_path: Path) -> int:
    """Verify every required file against ``manifest_path`` fail-closed."""
    try:
        entries = parse_manifest(manifest_path)
    except (OSError, UnicodeDecodeError, ValueError) as exc:
        print(f"FAIL: {exc}", file=sys.stderr)
        return 1

    errors: list[str] = []

    expected_set = set(MANIFEST_FILES)
    manifest_set = set(entries.keys())
    missing_entries = sorted(expected_set - manifest_set)
    extra_entries = sorted(manifest_set - expected_set)
    if missing_entries:
        errors.append(f"manifest missing required entries: {', '.join(missing_entries)}")
    if extra_entries:
        errors.append(f"manifest contains unexpected entries: {', '.join(extra_entries)}")

    for filename, expected_digest in sorted(entries.items()):
        target = base_dir / filename
        if not target.is_file():
            errors.append(f"missing file: {filename}")
            continue
        try:
            actual_digest = sha512_file(target)
        except OSError as exc:
            errors.append(f"unreadable file {filename}: {exc}")
            continue
        if not hmac.compare_digest(actual_digest, expected_digest):
            errors.append(
                f"digest mismatch for {filename}: expected {expected_digest}, got {actual_digest}"
            )

    if errors:
        for err in errors:
            print(f"FAIL: {err}", file=sys.stderr)
        return 1

    print(f"OK: verified {len(entries)} files against {manifest_path}")
    return 0


def run_self_test() -> int:
    """Exercise green verification plus 1-byte tamper and missing-file Red Witnesses."""
    with tempfile.TemporaryDirectory(prefix="tf_manifest_selftest_") as tmp:
        tmp_dir = Path(tmp)
        for name in MANIFEST_FILES:
            (tmp_dir / name).write_bytes(f"fixture content for {name}\n".encode("utf-8"))

        manifest_path = tmp_dir / "MANIFEST.sha512"
        lines = generate_manifest_lines(tmp_dir)
        manifest_path.write_text("\n".join(lines) + "\n", encoding="utf-8")

        green_rc = verify_manifest(tmp_dir, manifest_path)
        if green_rc != 0:
            print("SELF-TEST FAIL: expected green verification to return 0", file=sys.stderr)
            return 1

        target = tmp_dir / "main.tf"
        original = target.read_bytes()
        tampered = bytes([original[0] ^ 0x01]) + original[1:]
        target.write_bytes(tampered)
        tamper_rc = verify_manifest(tmp_dir, manifest_path)
        if tamper_rc == 0:
            print("SELF-TEST FAIL: expected 1-byte tamper Red Witness to return non-zero", file=sys.stderr)
            return 1

        target.unlink()
        missing_rc = verify_manifest(tmp_dir, manifest_path)
        if missing_rc == 0:
            print("SELF-TEST FAIL: expected missing-file Red Witness to return non-zero", file=sys.stderr)
            return 1

    print("SELF-TEST PASS: green=0, tamper_red_witness!=0, missing_red_witness!=0")
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Generate, verify, or self-test SHA-512 manifest for AoQ P4P Terraform files."
    )
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument(
        "--generate",
        action="store_true",
        help="Print SHA-512 manifest lines for required Terraform files.",
    )
    group.add_argument(
        "--verify",
        type=Path,
        metavar="MANIFEST",
        help="Verify required Terraform files against MANIFEST (fail-closed).",
    )
    group.add_argument(
        "--self-test",
        action="store_true",
        help="Run temp-dir green + 1-byte tamper Red Witness self-test.",
    )
    parser.add_argument(
        "--dir",
        type=Path,
        default=Path(__file__).resolve().parent,
        help="Directory containing Terraform files (defaults to script directory).",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    if args.self_test:
        return run_self_test()
    if args.generate:
        try:
            for line in generate_manifest_lines(args.dir):
                print(line)
        except OSError as exc:
            print(f"FAIL: {exc}", file=sys.stderr)
            return 1
        return 0
    return verify_manifest(args.dir, args.verify)


if __name__ == "__main__":
    raise SystemExit(main())
