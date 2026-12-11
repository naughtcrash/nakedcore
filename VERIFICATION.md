# NakedCore Formal Verification & Concurrency Report (`v0.1.0`)

> **Honesty Statement (Section 8 & 19):** NakedCore is **not** "100% formally verified end-to-end" down to transistors or inline x86-64 / AArch64 assembly. Hardware-independent logic (18 SPARK packages, **942 / 942 verification conditions**) is formally proved with `GNATprove` (`Z3`, `cvc5`, `Alt-Ergo`, zero unproved VCs, zero `pragma Assume` statements), concurrency protocols are model-checked with `TLA+` (`TLC`), and the isolated low-level hardware Trusted Computing Base (TCB) on both `x86_64` and `aarch64` is explicitly separated, wrapped with SPARK contracts, mechanically audited for `W^X` and zero-OS syscalls, and exercised via 27 unmocked QEMU integration tests.

---

## 1. GNATprove Formal Verification Summary (`make prove`)

Toolchain: `GNATprove 14.1.1` (`Why3 1.6.0`, provers `Z3`, `cvc5`, `Alt-Ergo`, `--level=2`, `-gnato` strict overflow checks).

| Verification Category | Total Checks | Flow Analysis | Automated SMT Provers | Justified | Unproved |
| :--- | ---: | ---: | ---: | ---: | ---: |
| **Initialization** | 162 | 162 | 0 | 0 | **0** |
| **Non-Aliasing** | 17 | 17 | 0 | 0 | **0** |
| **Run-time Checks (AoRTE: bounds, overflow, range, div)** | 387 | 0 | 387 | 0 | **0** |
| **Assertions & Loop Invariants** | 102 | 0 | 102 | 0 | **0** |
| **Functional Contracts (`Pre` / `Post`)** | 212 | 0 | 212 | 0 | **0** |
| **Termination (`Subprogram_Variant`)** | 62 | 44 | 18 | 0 | **0** |
| **Total** | **942** | **223 (24%)** | **719 (76%)** | **0** | **0** |

### Proved Subsystems & Functional Properties (`SPARK_Mode => On`)

1. **`NakedCore.Memory.Pages`** (`src/memory/nakedcore-memory-pages.ads/.adb`):
   - Absence of runtime errors, physical address alignment (`4 KiB`), canonical bounds (`< 2^52`), conservation (`Free_Count + Allocated_Count = Usable_Count`), frame non-overlap, protection of hardware/kernel reserved frames, owner-tag authorization on `Free_Page`, double-free rejection, and contiguous DMA frame allocation.
2. **`NakedCore.Memory.Page_Tables`** (`src/memory/nakedcore-memory-page_tables.ads/.adb`):
   - Strict `W^X` enforcement (`Entry_Is_WX_Safe`: no constructed 4 KiB PTE or 2 MiB PDE is ever simultaneously writable and executable) and pairwise disjointness across registered address-space regions.
3. **`NakedCore.Memory.Arena`** (`src/memory/nakedcore-memory-arena.ads/.adb`):
   - Overflow-free aligned bump slicing (`1, 2, 4, 8, 16, 64, 4096`), monotonic non-overlapping ranges, state preservation on `Status_Out_Of_Memory`, and complete zeroization/capacity restoration on `Reset_And_Zeroize`.
4. **`NakedCore.Memory.Pools`** (`src/memory/nakedcore-memory-pools.ads/.adb`):
   - Unique single-owner buffer handles (`Slot_Free` vs `Slot_Owned`), monotonic per-slot generation `Epoch` preventing double-release or stale-handle reuse, zero-copy cross-core `Transfer_Ownership`, conservation (`Free_Slots + Used_Slots = Pool_Capacity`), and mandatory payload zeroization on release.
5. **`NakedCore.Synchronization.Rings`** (`src/synchronization/nakedcore-synchronization-rings.ads/.adb`):
   - Bounded circular ring invariant (`Tail = (Head + Count) mod Ring_Capacity`), exact active-window slot validity, explicit backpressure on full ring, immediate slot zeroization on dequeue, and per-core work-stealing conservation.
6. **`NakedCore.Scheduling`** (`src/scheduling/nakedcore-scheduling.ads/.adb`):
   - Legal task lifecycle transitions (`Unused`, `Ready`, `Running`, `Blocked`, `Completed`), core affinity bounds (`Pinned_Core < Active_Cores`), and mutual exclusion per CPU core (`at most one Task_Running per core`).
7. **`NakedCore.Drivers.Virtio.Split_Ring`** (`src/drivers/virtio/nakedcore-drivers-virtio-split_ring.ads/.adb`):
   - VirtIO DMA split-virtqueue descriptor ownership (`Driver_Free -> Driver_Prepared -> Device_Owned -> Driver_Free`), conservation (`Free + Prepared + Inflight = Active_Size`), no double-submission, and fault-injection-safe rejection of out-of-range or unsubmitted `Used_Ring` IDs from untrusted/faulty PCI devices.
8. **`NakedCore.Networking` (`Checksum`, `Ethernet`, `ARP`, `IPv4`, `ICMP`, `UDP`, `TCP`, `Stack`)**:
   - Overflow-free RFC 1071 ones'-complement and transport pseudo-header checksums.
   - Bounds-safe parsing of untrusted wire frames; rejection of truncated frames, invalid `IHL` / `Data_Offset`, oversized lengths, IPv4 fragments, bad checksums, and illegal `SYN+FIN` headers.
   - Standards-compliant 11-state RFC 9293 `Legal_TCP_Transition` proof across passive open (`Listen -> Syn_Received -> Established`), active open (`Closed -> Syn_Sent -> Established`), data windowing, active/passive/simultaneous close (`Fin_Wait_1`, `Fin_Wait_2`, `Closing`, `Close_Wait`, `Last_Ack`, `Time_Wait`), `RST` handling, and exponential-backoff RTO timer sweeps.
9. **`NakedCore.Storage`, `NakedCore.Security`, `NakedCore.Tenancy`, `NakedCore.Observability`**:
   - LBA sector boundary proofs (`Start_LBA <= Total_Sectors - Sector_Count`), read-only enforcement, inflight request conservation, constant-time byte equality (`Constant_Time_Equal`), multi-tenant quota & global system capacity conservation with cross-tenant non-interference (`Other /= ID => Tenants(Other) = Old`), and strictly bounded telemetry event rings.

---

## 2. TLA+ Concurrency & State-Transition Verification (`make model-check`)

Model checker: `TLA+ TLC` (`tla2tools.jar v1.8.0`). Passing a TLA+ model verifies the concurrency protocol design under bounded parameters; conformance between the TLA+ model and the Ada/assembly implementation is maintained by structural correspondence and exercised via multicore QEMU tests (`1, 2, 4, 8, 16` cores).

| TLA+ Specification | Distinct States | Total States | Verified Properties | Corresponding Implementation |
| :--- | ---: | ---: | :--- | :--- |
| `MulticoreStartup.tla` | 33 | 39 | Safety (`NoTrampolineExecAfterLockdown`, `AtMostOneAPInTrampoline`, `WXEnforcedWhenDone`) + Liveness (`EventuallyAllOnlineAndLocked`) | `src/arch/x86_64/boot_entry.S`, `NakedCore.Arch.X86_64.Platform.Start_Application_Processors` |
| `ConcurrentRingAndOwnership.tla` | 6,318 | 20,656 | `RingPointersConsistent`, `NoDuplicateBufferInRing`, `UniqueOwnership`, `BufferConservation` | `NakedCore.Synchronization.Rings`, `NakedCore.Memory.Pools` |
| `DMADescriptorLifecycle.tla` | 176,076 | 452,341 | `NoDuplicateAvail`, `AvailEntriesAreDeviceOwned`, `InflightMatchesDeviceOwned`, `DescriptorConservation` under faulty-device injection | `NakedCore.Drivers.Virtio.Split_Ring`, `NakedCore.Drivers.Virtio.Net` |
| `SchedulerAndTenancy.tla` | 17,936 | 112,193 | `AtMostOneRunningPerCore`, `QuotaAndCapacityEnforced`, `LockMutualExclusion`, deadlock freedom | `NakedCore.Scheduling`, `NakedCore.Tenancy` |

---

## 3. Property Classification Matrix

| Property Category | Verification Mechanism | Status |
| :--- | :--- | :--- |
| Absence of runtime errors & memory allocator/ring/parser/TCP invariants | `GNATprove` (SMT formal proof, 942/942 VCs) | **Formally Proved** |
| SMP startup, ring buffer ownership, VirtIO DMA lifecycle, scheduler/quota protocols | `TLA+ TLC` exhaustive bounded model checking | **Model-Checked** |
| Freestanding ELF `W^X` segments, Multiboot2/PVH & ARM64 `Image` headers, zero OS syscalls, dead-code elimination | Mechanical ELF/disassembly/symbol inspection (`audit_baremetal_elf.py`, `verify_modularity.py`) | **Mechanically Audited** |
| Real `x86_64` & `aarch64` boot, `1..16` core LAPIC/PSCI+GICv2 SMP IPIs, VirtIO-PCI & VirtIO-MMIO v1/v2 DMA, UDP/TCP/HTTP `curl` interop | 27 unmocked QEMU TCG tests (`13 x86_64 + 14 aarch64`) + host unit/property/fuzz/fault-injection suites | **Empirically Tested** |
| Correct behaviour of CPU instructions, MMIO devices, firmware E820/ACPI/FDT/PSCI tables, GCC codegen | Explicit hardware/toolchain assumptions (`verification/assumptions/TCB_ASSUMPTIONS.md`) | **Assumed (TCB)** |
