# Contributing to NakedCore

NakedCore maintains strict engineering discipline around compile-time modularity, bounded resource consumption, and formal verification.

## 1. Local Toolchain Requirements

To reproduce the complete CI pipeline locally on Linux (`x86_64`) or macOS (`arm64` / `x86_64`):

- **Alire (`alr >= 2.1.1`)** with pinned toolchains:
  - `gnat_native = 14.2.1`
  - `gnat_x86_64_elf = 16.1.0`
  - `gprbuild >= 25.0`
  - `gnatprove = 14.1.1` (`Z3`, `cvc5`, `Alt-Ergo`)
- **QEMU (`qemu-system-x86_64`)** (TCG software emulation; KVM is not required)
- **GRUB2 Multiboot2 ISO tools** (optional, required only for `make image` ISO packaging): `grub-mkrescue` (or `x86_64-elf-grub-mkrescue`), `xorriso`, `mtools`
- **Java (`>= 17`) + TLA+ Tools (`tla2tools.jar v1.8.0`)** for `make model-check`
- **Python 3 (`>= 3.10`)** and `curl` for integration, modularity, and interoperability suites

## 2. Reproducing CI Locally

```bash
make setup                # Validate toolchains & build freestanding x86_64-elf RTS
make build                # Build all bare-metal ELF64 images & run W^X / zero-OS audits
make test                 # Run native unit, property, 50k-frame fuzz & fault-injection suites
make flow                 # Run GNATprove flow & initialization analysis
make prove                # Run GNATprove formal proofs (must finish with 0 unproved VCs)
make model-check          # Run TLA+ TLC exhaustive concurrency & DMA checks
make verify-modularity    # Verify unselected subsystems contribute 0 symbols in linker maps
make verify-reproducible  # Verify clean rebuilds produce identical SHA-256 ELF64 digests
make test-qemu            # Boot & test all images in QEMU (1..8 CPUs, 128M..2G, UDP, TCP, curl)
make benchmark            # Record binary footprints, boot times & QEMU TCG regression metrics
```

## 3. Mandatory Engineering Rules

1. **No Unnecessary OS Abstractions:** Do not add POSIX wrappers, shells, dynamic process loaders, or background services without a concrete server application requirement.
2. **Formal Verification First:** Keep hardware-independent logic in `SPARK_Mode => On`. Never weaken contracts, disable `-gnato` checks, justify away failed VCs without review, or introduce undocumented `pragma Assume` statements.
3. **Isolate the TCB:** Any assembly, port I/O, MMIO, or DMA transport must live in an explicitly documented `SPARK_Mode => Off` TCB package and be documented in `verification/assumptions/TCB_ASSUMPTIONS.md`.
4. **Honest Reporting:** Never claim physical hardware compatibility, full verification, or production performance based solely on QEMU emulation or partial proofs.
