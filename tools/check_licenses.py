#!/usr/bin/env python3
"""Verify repository license compliance and zero unapproved external dependencies."""

from __future__ import annotations

from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parents[1]


def main() -> None:
    license_file = REPO_ROOT / "LICENSE"
    if not license_file.is_file():
        raise AssertionError("Missing root LICENSE file")
    text = license_file.read_text(encoding="utf-8")
    if "Apache License" not in text or "Version 2.0" not in text:
        raise AssertionError("Root LICENSE is not Apache License 2.0")
    if "GCC-exception-3.1" not in text:
        raise AssertionError("Root LICENSE must disclose FSF GCC Runtime Library Exception for RTS specs")

    c_files = list((REPO_ROOT / "src").rglob("*.c"))
    if c_files:
        raise AssertionError(f"Unexpected C source files in src/: {c_files}")

    asm_files = sorted(str(p.relative_to(REPO_ROOT)) for p in (REPO_ROOT / "src").rglob("*.S"))
    expected_asm = [
        "src/arch/aarch64/boot_entry.S",
        "src/arch/x86_64/boot_entry.S",
    ]
    if asm_files != expected_asm:
        raise AssertionError(f"Expected isolated TCB assembly files {expected_asm}, found: {asm_files}")

    print(
        "[LICENSE & DEPENDENCY AUDIT PASS] Apache-2.0 root license valid, GCC-exception-3.1 "
        "RTS disclosure present, 0 C files in src/, 2 isolated assembly files "
        "(x86_64 & aarch64 boot_entry.S)."
    )


if __name__ == "__main__":
    main()
