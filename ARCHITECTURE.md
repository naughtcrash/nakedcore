# NakedCore Architecture

**Tagline:** *No general-purpose OS. No unnecessary abstractions. Just the infrastructure your application needs.*

---

## 1. Design Philosophy

NakedCore is a **compile-time SPARK/Ada bare-metal library and freestanding runtime**, not a general-purpose operating system. Applications link directly against only the `NakedCore.*` modules they select via GNAT project (`nakedcore.gpr`) scenario variables (`-XNAKEDCORE_ARCH=x86_64|aarch64`), producing a single static `ET_EXEC` ELF64 machine image (`37–88 KiB`) with zero unused subsystems.

```mermaid
flowchart TD
    App["Specialised SPARK/Ada Application (NakedKV, NakedDNS, NakedWeb, ...)"]
    App --> Boot["NakedCore.Boot (Init, Calibrated Clock, Panic, Capabilities)"]
    App --> Mem["NakedCore.Memory (Pages, W^X Page_Tables, Arena, Pools) [SPARK]"]
    App --> Sync["NakedCore.Synchronization.Rings & Scheduling [SPARK]"]
    App --> Net["NakedCore.Networking (Ethernet, ARP, IPv4/ICMP, UDP, RFC 9293 TCP) [SPARK]"]
    App --> Opt["Optional: Storage, Security, Tenancy, Observability [SPARK]"]

    Boot --> Plat["Arch.Active_Platform (x86_64 | aarch64) & Drivers.Serial [TCB]"]
    Net --> VNet["Drivers.Virtio.Net (PCI on x86_64 | MMIO v1/v2 on aarch64) [TCB]"]
    VNet --> SRing["Drivers.Virtio.Split_Ring [SPARK Proved DMA Ownership]"]
    Plat --> EntryX["x86_64: boot_entry.S (Multiboot2 + PVH, W^X CR3, LAPIC SMP) [TCB]"]
    Plat --> EntryA["aarch64: boot_entry.S (ARM64 Image, EL2->EL1, W^X TTBR0, PSCI SMP, GICv2) [TCB]"]
    Plat --> RTS["runtime/ & runtime_aarch64/ (Freestanding RTS with Per-Core Zeroized Secondary Stacks) [TCB]"]
```

---

## 2. Module & Compile-Time Profile Selection (`nakedcore.gpr`)

### Supported Profiles (`-XNAKEDCORE_PROFILE=<profile>`)
- `minimal` — Single-core foundation (`Boot` + `Serial`), smallest footprint (`38,320 B` for `hello.elf`).
- `networked` — Enables static networking configuration and bounded observability.
- `storage` — Enables bounded asynchronous block storage configuration.
- `multicore` — Enables up to 16 SMP cores, cache-line-isolated rings, and networking.
- `multitenant` — Enables logical multi-tenant quota accounting and authorization hooks.
- `debug` — Enables `-O1 -g -gnata` runtime assertions for diagnostics.
- `verified_release` — `-O2` production switches matching `GNATprove` proof assumptions.
- `performance` — `-O3` with observability disabled for minimum cycle overhead.

### Orthogonal Subsystem Switches
- `-XNC_MOD_MEMORY=true|false` (`src/memory/`)
- `-XNC_MOD_MULTICORE=true|false` (`src/synchronization/`, `src/cpu/`)
- `-XNC_MOD_SCHEDULING=true|false` (`src/scheduling/`)
- `-XNC_MOD_NETWORKING=true|false` (`src/drivers/pci/`, `src/drivers/virtio/`, `src/networking/**`)
- `-XNC_MOD_STORAGE=true|false` (`src/storage/`)
- `-XNC_MOD_TENANCY=true|false` (`src/security/`, `src/tenancy/`)
- `-XNC_MOD_OBSERVABILITY=true|false` (`src/observability/`)

Every unit is compiled with `-ffunction-sections -fdata-sections` and linked with `--gc-sections`. `tests/integration/verify_modularity.py` mechanically inspects linker maps (`.map`) and ELF symbol tables (`x86_64-elf-nm`) to verify that unselected subsystems contribute **zero symbols** to the final binary.

---

## 3. Boot Sequence & Memory Layout (`x86_64`)

Every NakedCore ELF64 binary includes **both**:
1. **Multiboot2 Header (`0xE85250D6`)** in `.boot` for BIOS/UEFI GRUB2 hybrid ISO boot (`make image`), and
2. **PVH Direct-Boot ELF `PT_NOTE` (`XEN_ELFNOTE_PHYS32_ENTRY = 18`)** in `.note.Xen` for sub-150ms direct hypervisor boot (`qemu-system-x86_64 -kernel app.elf` without BIOS/GRUB).

### Hardware `W^X` Page Table Layout
1. **`0x0000_0000` (4 KiB):** Unmapped `NULL` guard page (traps null dereferences).
2. **`0x0000_8000` (4 KiB):** SMP AP trampoline; mapped `RWX` only during `Start_Application_Processors`, then immediately remapped **`RO + NX`** via `nc_lock_trampoline_ro_nx` + `invlpg` (or immediately during `Boot.Initialize` when `Enable_Multicore = False`).
3. **`__rx_start .. __rx_end` (`>= 1 MiB`):** `.boot` + `.text` mapped **`Read-Only + Executable` (`RW=0, NX=0`)**, enforced even in Ring 0 by `CR0.WP=1`.
4. **`__ro_start .. __ro_end`:** `.note.Xen` + `.rodata` mapped **`Read-Only + Non-Executable` (`RW=0, NX=1`)**.
5. **`__rw_start .. __rw_end`:** `.data` + `.bss` mapped **`Read-Write + Non-Executable` (`RW=1, NX=1`)**, with unmapped `4 KiB` hardware guard pages `__bsp_guard_page` and `__ap_guard_page` beneath the `512 KiB` BSP stack and `16 x 32 KiB` AP stacks.
6. **`16 MiB .. 3 GiB`:** `2 MiB` Write-Back `RW + NX` RAM mappings; **`3 GiB .. 4 GiB`** (plus dynamic `Ensure_Physical_Mapped` 64-bit BAR pages above `4 GiB`): Uncached (`PCD | PWT`) `RW + NX` MMIO mappings.

---

## 3B. Boot Sequence & Memory Layout (`aarch64` — Phase 2)

Every NakedCore `aarch64` build (`-XNAKEDCORE_ARCH=aarch64`) emits both an ELF64 `ET_EXEC` binary (`app.elf`) and a raw ARM64 boot `Image` (`app.img`) featuring the standard 64-byte ARM64 `Image` magic header (`0x644D5241` at offset `+0x38`), bootable directly under `qemu-system-aarch64 -M virt -cpu cortex-a57 -kernel app.elf` (or `app.img`).

1. **Exception Level & FDT Preservation:** `src/arch/aarch64/boot_entry.S` loads at `0x4020_0000` (preserving QEMU's Flattened Device Tree at `0x4000_0000` or the explicit FDT pointer passed in `x0`), cleanly drops from `EL2` to `EL1h` if entered at `EL2`, enables FP/SIMD (`CPACR_EL1.FPEN = 0b11`), and installs a 2 KiB-aligned `VBAR_EL1` exception & IRQ vector table.
2. **Hardware `W^X` VMSAv8-64 `TTBR0_EL1` Page Tables (`SCTLR_EL1.WXN = 1`):**
   - `0x0000_0000` (`4 KiB`): Unmapped `NULL` guard page (traps null dereferences).
   - `0x0000_1000 .. 0x3FFF_FFFF`: `Device-nGnRnE` + `PXN/UXN` MMIO mappings covering GICv2 (`0x0800_0000` / `0x0801_0000`), PL011 UART (`0x0900_0000`), and VirtIO-MMIO (`0x0A00_0000 .. 0x0A00_3E00`).
   - `0x4020_0000 .. __image_end`: `4 KiB` L3 pages enforcing `RO + Executable` (`AP=10, PXN=0`) on `.boot` + `.text`, `RO + PXN/UXN` on `.rodata`, `RW + PXN/UXN` on `.data` + `.bss`, and unmapped `4 KiB` hardware guard pages `__bsp_guard_page` and `__ap_guard_page` beneath the `512 KiB` BSP stack and `16 x 32 KiB` AP stacks.
   - Remaining DRAM (`0x4000_0000 .. 0xFFFF_FFFF`): `Normal Write-Back Read/Write-Allocate Inner-Shareable` `RW + PXN/UXN` (`SCTLR_EL1.WXN = 1` enforces hardware Write-XOR-Execute across all translation levels).
3. **Timers, Interrupts, SMP & VirtIO-MMIO:**
   - **FDT Discovery:** Big-endian DTB parser extracts `/memory` RAM bounds, `/cpus/cpu@*` `MPIDR` hardware IDs, and `/psci` (`hvc` vs `smc`) conduit method.
   - **ARM Generic Timer:** Exact monotonic nanosecond/microsecond timestamps derived directly from `CNTFRQ_EL0` and `CNTPCT_EL0` (`ISB`-serialized).
   - **PSCI Multicore & GICv2 SGIs:** Secondary cores boot directly into 64-bit `_ap_psci_entry` via PSCI `0.2+` `CPU_ON` (`0xC400_0003`) — requiring **no transient `RWX` trampoline page** — and communicate via GICv2 Software Generated Interrupts (`SGI #1`), shutting down cleanly via PSCI `SYSTEM_OFF` (`0x8400_0008`).
   - **VirtIO-MMIO Networking:** `src/drivers/virtio/aarch64/nakedcore-drivers-virtio-net.adb` probes all 32 `QEMU virt` MMIO slots (`0x0A00_0000 + i*0x200`) and supports **both** VirtIO-MMIO v1 (Legacy, 10-byte net header) and VirtIO-MMIO v2 (Modern 1.0+, 12-byte net header), backed by the exact `SPARK_Mode => On` `NakedCore.Drivers.Virtio.Split_Ring` package.

---

## 4. Existing Project Integration (`NakedKV`)

During Milestone 0, the sibling `NakedKV` repository was audited read-only (left completely unmodified per repository isolation rules). NakedCore extracts, generalizes, and upgrades `NakedKV`'s bare-metal patterns while fixing key infrastructure limitations:
- **SMP-Safe Per-Core Secondary Stack:** `runtime/adainclude/s-secsta.adb` partitions `System.Secondary_Stack` across 17 cache-line-aligned per-core stack slots instead of a single shared global buffer.
- **Hardware-Calibrated Monotonic Clock:** Calibrates TSC via CPUID `0x15`/`0x16` + 8254 PIT Channel 2 (`10 ms` gate) rather than assuming a hardcoded `2.0 GHz` clock.
- **Native `gprbuild` & Dual PVH + Multiboot2 Boot:** Eliminates manual shell compilation loops and supports direct `-kernel` booting alongside UEFI GRUB2 ISOs.
- **SPARK-Verified Networking, VirtIO DMA & Full RFC 9293 TCP:** Moves Ethernet, ARP (with outbound gateway resolution), IPv4, ICMP, UDP, 11-state TCP, and VirtIO split-ring descriptor ownership from `SPARK_Mode => Off` into formally proved `SPARK_Mode => On` packages.

See [docs/application-development/GETTING_STARTED.md](docs/application-development/GETTING_STARTED.md) for the Milestone 6 `NakedKV` migration guide.
