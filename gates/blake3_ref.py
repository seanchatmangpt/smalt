#!/usr/bin/env python3
"""Refusal stub: executable BLAKE3 is prohibited (0xE820).

All gates must use stdlib hashlib.sha512 directly.
"""


class Blake3ForbiddenError(RuntimeError):
    """Raised whenever any caller attempts to invoke BLAKE3 (0xE820)."""


def blake3_bytes(data):
    """Refuse BLAKE3 usage fail-closed (0xE820)."""
    raise Blake3ForbiddenError("0xE820: BLAKE3 is forbidden; use hashlib.sha512")


def blake3_hex(data):
    """Refuse BLAKE3 usage fail-closed (0xE820)."""
    raise Blake3ForbiddenError("0xE820: BLAKE3 is forbidden; use hashlib.sha512")


if __name__ == "__main__":
    raise SystemExit("0xE820: blake3_ref is retired; use hashlib.sha512")
