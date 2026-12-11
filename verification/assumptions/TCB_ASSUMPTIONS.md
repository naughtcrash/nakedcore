# Trusted Computing Base (TCB) & Explicit Assumptions

NakedCore isolates all operations outside SPARK's formal semantics into clearly marked `SPARK_Mode => Off` packages and a single x86-64 assembly file (`src/arch/x86_64/boot_entry.S`). Zero `pragma Assume` statements are used in any `SPARK_Mode => On` unit.

## 1. Complete Inventory of Unverified TCB Components

| File / Package | Language | Reason Outside SPARK | Mitigation & Testing |
| :--- | :--- | :--- | :--- |
| `src/arch/x86_64/boot_entry.S` | x86-64 Asm | 32->64-bit Long Mode transition, CR0/CR3/CR4/EFER MSRs, initial `W^X` page tables, IDT ISR stubs, 16-bit SMP AP trampoline | Mechanically audited by `tools/audit_baremetal_elf.py`; booted across 1..16 cores in QEMU via both PVH and UEFI GRUB2 |
| `src/arch/aarch64/boot_entry.S` | AArch64 Asm | ARM64 `0x644D5241` boot header, `EL2->EL1` transition, `TTBR0_EL1` 3-level `W^X` + `SCTLR.WXN` MMU, `VBAR_EL1` vectors, PSCI `HVC`/`SMC` conduits & AP entry | Mechanically audited (`EM_AARCH64`, strict `W^X`, zero `svc` syscalls); booted across 1..8 cores on `qemu-system-aarch64 -M virt` |
| `runtime/` & `runtime_aarch64/` | Ada (`RTS`) | Freestanding `System`, per-core `Secondary_Stack`, `Last_Chance_Handler`, `memcpy`/`memmove`/`memset`/`memcmp` | Zero dynamic allocation; per-core stack-range isolation; zeroizes released secondary stack frames |
| `NakedCore.Arch.X86_64.*` | Ada (`TCB`) | x86-64 port I/O, MMIO, `cpuid`, `rdtsc`, `mfence`, atomics, 8259 PIC disable, IDT, PIT TSC calibration, Multiboot2/PVH/ACPI, LAPIC `INIT-SIPI-SIPI` | Post-SMP `nc_lock_trampoline_ro_nx` eliminates boot `RWX` page; tested across RAM & SMP matrices |
| `NakedCore.Arch.AArch64.*` & `Active_Platform` | Ada (`TCB`) | ARMv8-A MMIO, `CNTPCT_EL0`/`CNTFRQ_EL0`, `ldaxr`/`stlxr` atomics, FDT (`/memory`, `/cpus`, `/psci`) parser, GICv2 Distributor/CPU interface & SGI IPIs, PSCI `CPU_ON`/`SYSTEM_OFF` | Zero `RWX` pages even during boot; tested across `128M..2048M` RAM & `1..8` PSCI SMP cores |
| `NakedCore.Drivers.Serial` (`x86_64` & `aarch64`) | Ada (`TCB`) | 16550A COM1 (`0x3F8`) on `x86-64` and ARM PrimeCell PL011 MMIO (`0x0900_0000`) on `ARM64` | Wrapped by portable `SPARK_Mode => On` spec (`Serial_State`) |
| `NakedCore.Drivers.PCI` | Ada (`TCB`) | PCI Mechanism #1 (`0xCF8`/`0xCFC`) bus enumeration & BAR discovery (`x86-64`) | Bounded bus/slot/func loops; maps 64-bit MMIO BARs with `NX=1` |
| `NakedCore.Drivers.Virtio.Net` (`x86_64` & `aarch64`) | Ada (`TCB`) | VirtIO-PCI (`x86-64`) and VirtIO-MMIO v1 + Modern v2 (`ARM64` `0x0A00_0000`) physical DMA transports | Both delegate all descriptor index & ownership transitions to `SPARK_Mode => On` `Virtio.Split_Ring`; zeroize recycled DMA buffers |

## 2. Explicit Hardware & Toolchain Assumptions

1. **Compiler & Linker Soundness:** We assume `gnat_x86_64_elf` (GCC 16.1) and GNU `ld` preserve SPARK semantics when compiling with `-O2 -mno-red-zone -fno-pic -fno-pie` and linking against `linker/x86_64.ld`.
2. **Bootloader & Firmware Tables:** We assume the Multiboot2 bootloader (GRUB2) or PVH hypervisor (`qemu -kernel`) loads `PT_LOAD` segments at their physical addresses (`>= 1 MiB`), enters in 32-bit protected mode with valid E820/PVH memory map descriptors, and supplies well-formed ACPI MADT/SRAT/DMAR tables when present (all ACPI table lengths are bounds-checked to `<= 32 KiB` before traversal).
3. **DMA Coherency & IOMMU State:** On x86-64 cache-coherent PCI buses without active per-device IOMMU domain tables, Bus-Master PCI devices (such as `virtio-net-pci`) can DMA to physical RAM if misconfigured. `Platform.Parse_DMAR` quiesces stale pre-boot UEFI VT-d translation tables at startup, and `Virtio.Net` restricts descriptor physical pointers strictly to static `4 KiB`-aligned `RX_Buffers`/`TX_Buffers` arenas. Full per-device IOMMU isolation is planned for Milestone 7.
