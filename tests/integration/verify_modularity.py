#!/usr/bin/env python3
"""Verify compile-time module elimination, linker maps, symbol tables, and build reproducibility
across both x86_64 (Phase 1) and aarch64 (Phase 2) bare-metal images."""

from __future__ import annotations

import hashlib
import shutil
import subprocess
import sys
from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parents[2]


def examples_dir(arch: str) -> Path:
    if arch == "aarch64":
        return REPO_ROOT / "build" / "aarch64" / "examples"
    return REPO_ROOT / "build" / "examples"


def find_nm(arch: str) -> str:
    alire_root = Path.home() / ".local" / "share" / "alire" / "toolchains"
    prefix = "x86_64-elf" if arch == "x86_64" else "aarch64-elf"
    if alire_root.is_dir():
        matches = sorted(alire_root.glob(f"gnat_{arch}_elf*/bin/{prefix}-nm"))
        if matches:
            return str(matches[-1])
    for name in (f"{prefix}-nm", "nm"):
        path = shutil.which(name)
        if path:
            return path
    raise RuntimeError(f"{prefix}-nm not found")


def get_symbols(nm_bin: str, elf_path: Path) -> list[str]:
    out = subprocess.run(
        [nm_bin, str(elf_path)], capture_output=True, text=True, check=True
    ).stdout
    syms = []
    for line in out.splitlines():
        parts = line.split()
        if parts:
            syms.append(parts[-1].lower())
    return syms


def verify_arch_symbol_isolation(arch: str) -> None:
    ex_dir = examples_dir(arch)
    nm_bin = find_nm(arch)

    specs = [
        (
            "hello",
            ex_dir / "hello" / "hello.elf",
            ["nakedcore__boot", "nakedcore__drivers__serial"],
            [
                "nakedcore__memory__",
                "nakedcore__cpu__",
                "nakedcore__scheduling__",
                "nakedcore__drivers__pci__",
                "nakedcore__drivers__virtio__",
                "nakedcore__networking__",
                "nakedcore__storage__",
                "nakedcore__tenancy__",
                "nakedcore__observability__",
            ],
        ),
        (
            "memory",
            ex_dir / "memory" / "memory.elf",
            ["nakedcore__memory__pages", "nakedcore__memory__arena", "nakedcore__memory__pools"],
            [
                "nakedcore__cpu__",
                "nakedcore__drivers__virtio__",
                "nakedcore__networking__",
                "nakedcore__storage__",
                "nakedcore__tenancy__",
                "nakedcore__observability__",
            ],
        ),
        (
            "multicore",
            ex_dir / "multicore" / "multicore.elf",
            ["nakedcore__cpu__", "nakedcore__synchronization__rings", "nakedcore__scheduling__"],
            [
                "nakedcore__memory__",
                "nakedcore__drivers__virtio__",
                "nakedcore__networking__",
                "nakedcore__storage__",
                "nakedcore__tenancy__",
            ],
        ),
        (
            "udp_echo",
            ex_dir / "udp_echo" / "udp_echo.elf",
            ["nakedcore__drivers__virtio__net", "nakedcore__networking__udp"],
            [
                "nakedcore__memory__",
                "nakedcore__cpu__",
                "nakedcore__storage__",
                "nakedcore__tenancy__",
                "nakedcore__observability__",
            ],
        ),
        (
            "http_server",
            ex_dir / "http_server" / "http_server.elf",
            [
                "nakedcore__memory__pages",
                "nakedcore__cpu__",
                "nakedcore__networking__tcp",
                "nakedcore__observability__",
            ],
            [
                "nakedcore__storage__",
                "nakedcore__tenancy__",
            ],
        ),
    ]

    sizes: dict[str, int] = {}
    for app_name, elf_path, must_have, must_not_have in specs:
        if not elf_path.is_file():
            raise AssertionError(f"[{arch}] Missing built image: {elf_path}")
        map_path = elf_path.with_suffix(".map")
        if not map_path.is_file():
            raise AssertionError(f"[{arch}] Missing linker map: {map_path}")

        sizes[app_name] = elf_path.stat().st_size
        syms = get_symbols(nm_bin, elf_path)

        for req in must_have:
            if not any(req in s for s in syms):
                raise AssertionError(f"[{arch}:{app_name}] Expected module symbol '{req}' missing")
        for forbidden in must_not_have:
            leaked = [s for s in syms if forbidden in s]
            if leaked:
                raise AssertionError(
                    f"[{arch}:{app_name}] Unselected module '{forbidden}' leaked into binary: {leaked[:5]}"
                )

        print(
            f"[MODULARITY PASS] ({arch}) {app_name:11s}: size={sizes[app_name]:6d} B | "
            f"required={len(must_have)} present | {len(must_not_have)} unselected subsystems 0 symbols"
        )

    if not (sizes["hello"] < sizes["memory"] < sizes["udp_echo"] < sizes["http_server"]):
        raise AssertionError(f"[{arch}] Unexpected progressive size ordering: {sizes}")
    print(f"[SIZE PROGRESSION PASS] ({arch}) {sizes}")


def verify_reproducible_build(arch: str) -> None:
    ex_dir = examples_dir(arch)
    hello_elf = ex_dir / "hello" / "hello.elf"
    obj_root = (REPO_ROOT / "build" / "aarch64") if arch == "aarch64" else (REPO_ROOT / "build")
    build_script = REPO_ROOT / "tools" / "build_image.sh"

    for attempt in (1, 2):
        shutil.rmtree(ex_dir / "hello" / "obj", ignore_errors=True)
        shutil.rmtree(obj_root / "obj_baremetal_minimal", ignore_errors=True)
        subprocess.run(
            [
                str(build_script),
                "examples/hello/hello.gpr",
                "no",
                f"-XNAKEDCORE_ARCH={arch}",
                "-XNAKEDCORE_PROFILE=minimal",
            ],
            cwd=str(REPO_ROOT),
            capture_output=True,
            check=True,
        )
        if attempt == 1:
            digest_1 = hashlib.sha256(hello_elf.read_bytes()).hexdigest()
        else:
            digest_2 = hashlib.sha256(hello_elf.read_bytes()).hexdigest()

    if digest_1 != digest_2:
        raise AssertionError(f"[{arch}] Non-reproducible build! {digest_1} != {digest_2}")
    print(f"[REPRODUCIBILITY PASS] ({arch}) Bit-for-bit identical SHA-256: {digest_1}")


if __name__ == "__main__":
    arches = []
    if (examples_dir("x86_64") / "hello" / "hello.elf").is_file():
        arches.append("x86_64")
    if (examples_dir("aarch64") / "hello" / "hello.elf").is_file():
        arches.append("aarch64")
    if not arches:
        raise RuntimeError("No built bare-metal images found to verify")

    for a in arches:
        verify_arch_symbol_isolation(a)
        if "--repro" in sys.argv:
            verify_reproducible_build(a)
