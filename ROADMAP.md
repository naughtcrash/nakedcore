# NakedCore Roadmap

NakedCore is developed incrementally, driven strictly by demonstrated server application requirements rather than general-purpose OS feature checklists.

## Current Milestone Status (`v0.1.0`)

| Milestone | Scope | Status |
| :--- | :--- | :--- |
| **Milestone 0** | Architecture boundaries, read-only `NakedKV` audit, bare-metal GNAT/GNATprove/QEMU/TLA+ toolchain validation | **Completed** |
| **Milestone 1** | Minimal bootable x86-64 image (`hello.elf`, `38,320 B`), SMP-safe freestanding Ada RTS, UART serial, deterministic PVH + UEFI GRUB2 boot | **Completed** |
| **Milestone 2** | Formally verified `Pages`, `W^X Page_Tables`, `Arena`, and unique-ownership `Pools` (`GNATprove` zero unproved VCs) | **Completed** |
| **Milestone 3** | ACPI/MADT/SRAT/DMAR topology discovery, 1..16 core SMP AP bringup, LAPIC IPIs, cache-line-isolated `Rings`, `Scheduling`, 4 `TLA+` models | **Completed** |
| **Milestone 4** | PCI enumeration, verified `Virtio.Split_Ring` DMA tracker, `Virtio.Net`, SPARK-verified Ethernet/ARP/IPv4/ICMP/UDP & 11-state RFC 9293 TCP | **Completed** |
| **Milestone 5** | Modular compile-time selection (`hello`, `udp_echo`, `tcp_echo`, `http_server`, `template`) with verified linker-map dead-code elimination | **Completed** |
| **Phase 2 (ARM64)** | Freestanding `aarch64-elf` RTS, `QEMU virt`, `EL2->EL1` `TTBR0_EL1` `W^X` MMU, PL011 UART, FDT, Generic Timers, GICv2 + SGIs, PSCI `CPU_ON`/`SYSTEM_OFF`, VirtIO-MMIO v1 & Modern v2 | **Completed** |
| **Milestone 6** | `NakedKV` repository migration onto `NakedCore` dependency (integration guide prepared; awaits explicit repository modification approval) | **Planned / Ready** |
| **Milestone 7** | VirtIO-Blk/NVMe hardware drivers, Modern VirtIO-PCIe MMIO, IPv6/NDP, multi-segment TCP sliding TX window & out-of-order reassembly, hardware-enforced Ring-3/IOMMU tenant isolation, cloud platform validation (Firecracker, AWS Nitro/Graviton, GCP, Azure), RISC-V 64 (Phase 3) | **Planned** |

## Future Specialised Appliances on NakedCore

- **NakedKV** — Multi-tenant bare-metal key-value database
- **NakedDNS** — Authoritative & recursive UDP/TCP DNS server
- **NakedWeb** — Static & application HTTP server
- **NakedProxy** — Layer-4/Layer-7 reverse proxy and load balancer
- **NakedMQ** — Bounded-latency message broker
- **NakedSQL** — Relational database engine
