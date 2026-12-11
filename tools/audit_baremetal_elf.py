#!/usr/bin/env python3
"""Mechanical zero-OS & W^X ELF64 binary auditor for NakedCore (x86_64 & aarch64)."""

from __future__ import annotations

import shutil
import struct
import subprocess
import sys
from pathlib import Path


PT_LOAD = 1
PT_DYNAMIC = 2
PT_INTERP = 3
PT_NOTE = 4

PF_X = 0x1
PF_W = 0x2

EM_X86_64 = 62
EM_AARCH64 = 183

MB2_MAGIC = 0xE85250D6
PVH_NOTE_TYPE = 18
ARM64_IMAGE_MAGIC = 0x644D5241


def find_objdump(arch: str) -> str:
    alire_root = Path.home() / ".local" / "share" / "alire" / "toolchains"
    prefix = "x86_64-elf" if arch == "x86_64" else "aarch64-elf"
    if alire_root.is_dir():
        matches = sorted(alire_root.glob(f"gnat_{arch}_elf*/bin/{prefix}-objdump"))
        if matches:
            return str(matches[-1])
    for name in (f"{prefix}-objdump", "objdump"):
        path = shutil.which(name)
        if path:
            return path
    raise RuntimeError(f"{prefix}-objdump not found")


def audit_elf(elf_path: Path) -> None:
    data = elf_path.read_bytes()
    if len(data) < 64 or data[:4] != b"\x7fELF":
        raise AssertionError(f"{elf_path}: not a valid ELF binary")

    ei_class, ei_data = data[4], data[5]
    if ei_class != 2 or ei_data != 1:
        raise AssertionError(f"{elf_path}: expected 64-bit little-endian ELF64")

    (
        e_type,
        e_machine,
        _e_version,
        e_entry,
        e_phoff,
        _e_shoff,
        _e_flags,
        _e_ehsize,
        e_phentsize,
        e_phnum,
        _e_shentsize,
        _e_shnum,
        _e_shstrndx,
    ) = struct.unpack_from("<HHIQQQIHHHHHH", data, 16)

    if e_type != 2:
        raise AssertionError(f"Expected static ET_EXEC (2), got {e_type}")
    if e_machine not in (EM_X86_64, EM_AARCH64):
        raise AssertionError(f"Expected EM_X86_64 (62) or EM_AARCH64 (183), got {e_machine}")

    arch = "x86_64" if e_machine == EM_X86_64 else "aarch64"
    min_entry = 0x100000 if arch == "x86_64" else 0x40200000
    if e_entry < min_entry:
        raise AssertionError(f"[{arch}] Expected physical entry >= {hex(min_entry)}, got {hex(e_entry)}")

    load_segments = []
    has_pvh_note = False
    first_rx_offset = None

    for idx in range(e_phnum):
        off = e_phoff + idx * e_phentsize
        p_type, p_flags, p_offset, p_vaddr, _p_paddr, p_filesz, p_memsz, _p_align = (
            struct.unpack_from("<IIQQQQQQ", data, off)
        )
        if p_type in (PT_INTERP, PT_DYNAMIC):
            raise AssertionError(f"Forbidden dynamic/OS program header p_type={p_type}")
        if p_type == PT_LOAD:
            if (p_flags & PF_W) and (p_flags & PF_X):
                raise AssertionError(
                    f"W^X violation on PT_LOAD[{idx}] vaddr={hex(p_vaddr)} flags={hex(p_flags)}"
                )
            if (p_flags & PF_X) and first_rx_offset is None:
                first_rx_offset = p_offset
            load_segments.append((idx, p_flags, p_vaddr, p_memsz))
        elif p_type == PT_NOTE and p_filesz >= 20 and arch == "x86_64":
            namesz, _descsz, ntype = struct.unpack_from("<III", data, p_offset)
            name = data[p_offset + 12 : p_offset + 12 + namesz]
            if ntype == PVH_NOTE_TYPE and name.startswith(b"Xen"):
                pvh_entry = struct.unpack_from("<I", data, p_offset + 16)[0]
                if pvh_entry >= 0x100000:
                    has_pvh_note = True

    if len(load_segments) < 2:
        raise AssertionError(f"Expected >= 2 W^X PT_LOAD segments, got {len(load_segments)}")

    if arch == "x86_64":
        search_window = data[: min(len(data), 65536)]
        mb2_ok = False
        pos = 0
        while True:
            idx = search_window.find(struct.pack("<I", MB2_MAGIC), pos)
            if idx < 0 or idx + 16 > len(search_window):
                break
            magic, mb_arch, length, csum = struct.unpack_from("<IIII", search_window, idx)
            if mb_arch == 0 and ((magic + mb_arch + length + csum) & 0xFFFFFFFF) == 0:
                mb2_ok = True
                break
            pos = idx + 4

        if not mb2_ok:
            raise AssertionError("Valid Multiboot2 header not found in first 64 KiB")
        if not has_pvh_note:
            raise AssertionError("Valid x86 PVH direct-boot PT_NOTE not found")
        boot_badge = "Multiboot2=OK, PVH=OK"
        forbidden = ("syscall", "sysenter", "int    $0x80")
    else:
        if first_rx_offset is None or first_rx_offset + 64 > len(data):
            raise AssertionError("Missing executable ARM64 boot segment")
        arm64_magic = struct.unpack_from("<I", data, first_rx_offset + 0x38)[0]
        if arm64_magic != ARM64_IMAGE_MAGIC:
            raise AssertionError(
                f"Expected ARM64 boot header magic 0x644D5241 at +0x38, got {hex(arm64_magic)}"
            )
        boot_badge = "ARM64ImageHdr=OK"
        forbidden = ("svc\t", "svc ")

    objdump = find_objdump(arch)
    dis = subprocess.run(
        [objdump, "-d", str(elf_path)], capture_output=True, text=True, check=True
    ).stdout
    for line in dis.splitlines():
        parts = line.split("\t")
        if len(parts) >= 3:
            insn = parts[2].strip()
            for bad in forbidden:
                if insn == bad or insn.startswith(bad):
                    raise AssertionError(f"Forbidden OS syscall instruction in {arch} binary: {line}")

    print(
        f"[ELF-AUDIT PASS] ({arch}) {elf_path.name}: size={len(data)}B, entry={hex(e_entry)}, "
        f"PT_LOAD={len(load_segments)} (strict W^X), {boot_badge}, zero-syscalls=OK"
    )


if __name__ == "__main__":
    if len(sys.argv) < 2:
        print("Usage: audit_baremetal_elf.py <elf_file> [...]", file=sys.stderr)
        sys.exit(2)
    for arg in sys.argv[1:]:
        audit_elf(Path(arg))
