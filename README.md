# NakedCore — Formally Verifiable Bare-Metal Infrastructure Framework

**No general-purpose OS. No unnecessary abstractions. Just the infrastructure your application needs.**

[![License: Apache 2.0](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)
[![Language: SPARK / Ada 2022](https://img.shields.io/badge/Language-SPARK_%2F_Ada_2022-green.svg)](VERIFICATION.md)
[![Architecture: x86_64 & aarch64](https://img.shields.io/badge/Arch-x86__64_%7C_aarch64-orange.svg)](ARCHITECTURE.md)

> **Experimental Project & AI-Assistance Disclaimer (Section 19):**
> NakedCore (`v0.2.0`) is an **experimental open-source systems infrastructure framework** developed with AI-assisted engineering (Google Antigravity) and validated through automated compiler, `GNATprove` formal proof, `TLA+` (`TLC`) model checking, and unmocked QEMU bare-metal execution across **both `x86-64` and `ARM64` (`aarch64`)**. It is **not** certified for safety-critical or production cloud workloads, has **not** undergone third-party security certification, and has currently been tested on QEMU `x86-64` (`pc`) and `ARM64` (`virt`) virtual hardware rather than physical multi-vendor bare-metal servers.

---

## 1. What NakedCore Is — and What It Is Not

### What NakedCore Is
NakedCore is a **compile-time modular SPARK/Ada library and freestanding bare-metal runtime** (`NaughtCrash/nakedcore`) that allows specialised server applications—such as `NakedKV`, `NakedDNS`, `NakedWeb`, `NakedProxy`, `NakedMQ`, and `NakedSQL`—to link only the infrastructure subsystems they actually require and compile directly into standalone, bootable `37–78 KiB` machine images.

### What NakedCore Is Not
- **Not a general-purpose operating system** or Linux clone.
- **No shell, package manager, dynamic process loader, desktop environment, or mandatory POSIX socket/syscall layer.**
- **No mandatory Ring-3/Ring-0 system-call transitions or mandatory process scheduler:** applications can run directly on dedicated CPU cores in Ring 0 with hardware `W^X` memory protection and bounded static memory.
- **No background daemons** unrelated to the linked application.

---

## 2. Current Implementation Status vs. Planned Features

| Subsystem | Implemented & Verified Today (`v0.1.0`) | Planned (Milestones 6 & 7) |
| :--- | :--- | :--- |
| **Architectures & Boot** | **Phase 1 `x86-64`** (dual PVH `-kernel` + UEFI GRUB2 Multiboot2 ISO) **AND Phase 2 `ARM64` (`aarch64`)** (`QEMU virt`, `EL2->EL1`, `TTBR0_EL1` `W^X` + `SCTLR.WXN`, dual ELF64 + `0x644D5241` `Image`, `~37 ms` boot) | **Phase 3 `RISC-V 64`** (`SBI`), AWS Nitro / Graviton / Firecracker / physical server validation |
| **Ada/SPARK Runtime** | Zero-heap freestanding `x86_64-elf` & `aarch64-elf` runtimes with **SMP-safe per-core zeroized secondary stacks**, deterministic `Last_Chance_Handler`, PIT-calibrated TSC (`x86_64`) & ARM Generic Timer `CNTPCT_EL0` (`aarch64`) | Hardware performance counter (`PMC` / `PMU`) drivers |
| **Memory (`SPARK`)** | Bounded `4 KiB` physical frame allocator (`Pages`), `W^X` PTE/PDE & disjoint region validator (`Page_Tables`), aligned `Arena`, unique-ownership `Pools` with epoch stale-handle protection | NUMA-local physical frame pools, dynamic high-RAM > 4 GiB frame windows |
| **CPU, SMP & Scheduling** | `x86-64` ACPI + LAPIC `INIT-SIPI-SIPI` (`1..16` CPUs) **AND `ARM64` FDT + PSCI `CPU_ON` + GICv2 SGI IPIs (`1..8+` CPUs)**, `SPARK` cache-line rings + work stealing + task state machine | Hardware preemptive context switching, GICv3 redistributor system registers |
| **Drivers & Networking** | `x86-64` 16550A UART + PCI + VirtIO-PCI **AND `ARM64` PL011 UART + VirtIO-MMIO (both Legacy v1 & Modern 1.0+ v2)**, `SPARK`-verified `Virtio.Split_Ring`, Ethernet, ARP, IPv4, ICMP, UDP, and **11-state RFC 9293 TCP** | Modern VirtIO-PCIe MMIO, Intel `e1000`/`ixgbe`, multi-MSS TCP TX sliding window & out-of-order reassembly, IPv6/NDP, DHCP |
| **Storage, Tenancy & Observability** | `SPARK`-verified bounded async block I/O queue (`Storage`), logical multi-tenant quota accounting & authorization (`Tenancy`), constant-time byte compare (`Security`), bounded circular telemetry (`Observability`) | `Virtio.Block` & `NVMe` hardware transport drivers, hardware-enforced Ring-3/IOMMU untrusted-code isolation |

---

## 3. Formal Verification & Testing Coverage

Every claim in this repository is backed by reproducible local and CI execution (`make prove`, `make model-check`, `make test`, `make test-qemu`):

- **`GNATprove` Formal Proofs (`VERIFICATION.md`):** **942 / 942 verification conditions proved (100%, 0 unproved, 0 justified, 0 `pragma Assume`)** across all 18 hardware-independent SPARK packages (`Z3` + `cvc5` + `Alt-Ergo`, `--level=2`, `-gnato`).
- **`TLA+` Concurrency & DMA Model Checking (`verification/tla/`):** 4 exhaustive `TLC` specifications (`MulticoreStartup`, `ConcurrentRingAndOwnership`, `DMADescriptorLifecycle`, `SchedulerAndTenancy`) verifying safety, liveness, conservation, and faulty-device DMA rejection across `585,000+` generated states.
- **Host Testing (`tests/`):** 65 deterministic unit checks, `200,630` randomized property-based checks, `50,000` adversarial protocol-fuzzing mutations + regression corpus, and 21 fault-injection scenarios (memory exhaustion, dropped-SYN RTO recovery, duplicate/reordered segments, peer `RST`, faulty VirtIO DMA IDs, noisy-neighbor tenant quota exhaustion).
- **Unmocked Bare-Metal QEMU Testing (`tests/integration/`):** **27 end-to-end QEMU TCG runs** (`13` on `x86-64` + `14` on `ARM64` `QEMU virt`) testing PVH, UEFI ISO & ARM64 `Image` boot, `128 MiB / 512 MiB / 2 GiB` RAM discovery, `1 / 2 / 4 / 8` SMP cores with real LAPIC & GIC SGI IPIs, live VirtIO-PCI and VirtIO-MMIO (v1 & Modern v2) UDP echo, RFC 9293 TCP echo, and real `curl` HTTP/1.1 interoperability on both architectures.

---

## 4. Example Applications & Measured Footprints

All example applications live under [`examples/`](examples/) and compile into standalone `W^X` ELF64 images with zero OS syscalls:

| Application | Selected Modules | ELF64 Size | `.text` | Static RAM (`.text+.data+.bss`) |
| :--- | :--- | ---: | ---: | ---: |
| [`examples/hello`](examples/hello/) | `Boot`, `Serial` (`minimal` profile) | **38,320 B** | 17,862 B | 1.42 MiB |
| [`examples/memory`](examples/memory/) | + `Memory` (`Pages`, `Arena`, `Pools`) | **43,856 B** | 21,958 B | 1.42 MiB |
| [`examples/multicore`](examples/multicore/) | + `CPU`, `Synchronization.Rings`, `Scheduling` | **45,232 B** | 21,958 B | 1.44 MiB |
| [`examples/udp_echo`](examples/udp_echo/) | `Boot`, `Serial`, `PCI`, `Virtio.Net`, `UDP/ARP/IPv4` | **68,632 B** | 38,342 B | 1.59 MiB |
| [`examples/tcp_echo`](examples/tcp_echo/) | + `RFC 9293 TCP` dual-stack `:9000`/`:9001` | **73,144 B** | 42,438 B | 1.59 MiB |
| [`examples/http_server`](examples/http_server/) | `Boot`, `Memory`, `Multicore`, `TCP/HTTP`, `Observability` | **79,040 B** | 42,438 B | 1.63 MiB |
| [`examples/template`](examples/template/) | Minimal starter template for external apps | **38,320 B** | 17,862 B | 1.42 MiB |

*(Note: Static RAM includes preallocated `512 KiB` BSP stack, `16 x 32 KiB` AP stacks, `17 x 16 KiB` per-core secondary stacks, and static `W^X` page tables.)*

---

## 5. Quick Start & Developer Commands

See [`CONTRIBUTING.md`](CONTRIBUTING.md) for pinned Alire (`gnat_x86_64_elf=16.1.0`, `gnat_native=14.2.1`, `gnatprove=14.1.1`), QEMU, and TLA+ setup.

```bash
make setup                # Verify toolchains & build freestanding SMP-safe Ada RTS
make build                # Build all bare-metal ELF64 appliances & audit W^X / zero-OS compliance
make image                # Package hybrid BIOS/UEFI Multiboot2 ISOs
make run                  # Boot minimal hello.elf directly in QEMU (-kernel PVH)
make prove                # Run GNATprove formal verification (enforces 0 unproved VCs)
make model-check          # Run TLA+ TLC model checker across all 4 concurrency specs
make test                 # Run native unit, property, fuzz & fault-injection suites
make test-qemu            # Run all 13 unmocked QEMU boot, SMP, UDP, TCP & curl HTTP tests
make verify-modularity    # Verify unselected modules contribute 0 symbols in linker maps
make verify-reproducible  # Verify clean rebuilds produce bit-for-bit identical SHA-256 ELF64s
make benchmark            # Run footprint, boot-latency & QEMU TCG regression benchmarks
```

---

## 6. Known Limitations

1. **Trusted Computing Base (`TCB`):** `boot_entry.S`, freestanding RTS memory builtins, x86-64 port/MMIO registers, SMP `INIT-SIPI-SIPI`, PCI config cycles, and VirtIO physical buffer copies are in `SPARK_Mode => Off` (`verification/assumptions/TCB_ASSUMPTIONS.md`).
2. **VirtIO & Storage Drivers:** `Virtio.Net` currently implements the VirtIO PCI legacy/transitional I/O BAR interface (`0x1AF4:0x1000`); `NakedCore.Storage` provides the verified async block-request queue, while physical `Virtio.Block` and `NVMe` hardware drivers are scheduled for Milestone 7.
3. **TCP Throughput Windowing:** `NakedCore.Networking.TCP` implements the full 11-state RFC 9293 lifecycle with a `4 KiB` receive flow-control window and `1-MSS` (`1400 B`) in-flight unacknowledged TX segment per connection with exponential-backoff RTO; multi-segment TX sliding windows, SACK, and out-of-order segment reassembly queues are not yet implemented.
4. **Logical vs. Hardware Multi-Tenancy:** `NakedCore.Tenancy` enforces logical resource quotas within a trusted SPARK/Ada service binary; executing untrusted third-party native code requires Ring-3/VMX address-space and IOMMU isolation (see [`SECURITY.md`](SECURITY.md)).
5. **QEMU TCG Benchmarks:** Performance metrics produced by `make benchmark` run under QEMU TCG software emulation + SLIRP NAT for regression tracking and must **not** be interpreted as physical bare-metal NIC throughput or latency.

---

## 7. Documentation Map

- [`ARCHITECTURE.md`](ARCHITECTURE.md) — Module hierarchy, GPR profiles, dual PVH/Multiboot2 boot, `W^X` memory layout, and `NakedKV` extraction architecture.
- [`VERIFICATION.md`](VERIFICATION.md) — Full `GNATprove` (`942/942` VCs) and `TLA+` (`TLC`) verification report.
- [`verification/assumptions/TCB_ASSUMPTIONS.md`](verification/assumptions/TCB_ASSUMPTIONS.md) — Complete inventory of `SPARK_Mode => Off` TCB components and hardware assumptions.
- [`SECURITY.md`](SECURITY.md) — Threat profiles, public-internet parser hardening, and TLS guidance.
- [`ROADMAP.md`](ROADMAP.md) — Milestones 0–7 status and future `Naked*` appliance roadmap.
- [`docs/application-development/GETTING_STARTED.md`](docs/application-development/GETTING_STARTED.md) — Application template guide & Milestone 6 `NakedKV` integration plan.
- [`CONTRIBUTING.md`](CONTRIBUTING.md) — Reproducible local CI instructions and engineering rules.
