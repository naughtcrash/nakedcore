# NakedCore Security Architecture

## 1. Execution & Threat Profiles

NakedCore explicitly distinguishes two operational models and refuses to conflate logical type safety with hardware memory isolation:

### Profile A — Trusted Dedicated Application (`Profile_Trusted_Single_Service`)
- **Target:** A single specialised server application (e.g., `NakedKV`, `NakedDNS`, `NakedWeb`, `NakedProxy`) executing on dedicated bare-metal hardware or inside an isolated cloud VM/microVM.
- **Properties:** Minimal binary attack surface (`37–78 KiB` total machine image), no shell, no unused daemons, no system-call dispatch table, no dynamic heap requirement, hardware `W^X` (`CR0.WP=1` + `IA32_EFER.NXE=1`), unmapped `NULL` page (`0x0`), unmapped BSP/AP hardware stack guard pages, and post-SMP `RO+NX` lockdown of the `0x8000` AP trampoline (leaving zero `RWX` pages at runtime).

### Profile B — Multi-Tenant Infrastructure (`Profile_Logical_Multi_Tenant` vs `Profile_Hardware_Isolated_Multi_Tenant`)
- **Logical Multi-Tenancy (Implemented & Proved in `NakedCore.Tenancy`):**
  Provides formally verified tenant-scoped resource identifiers, memory page quotas, connection quotas, storage block quotas, CPU work budgets, network byte rate budgets, cross-tenant authorization checks (`Authorize_Resource`), and deterministic teardown reclamation (`Teardown_And_Cleanup`). Suitable when a **single trusted SPARK/Ada server binary** (such as a multi-tenant key-value store or DNS service) processes network requests on behalf of multiple logical tenants.
- **Untrusted Native Guest Code (Requires Hardware Isolation — Planned Milestone 7):**
  **SPARK contracts alone DO NOT prevent arbitrary untrusted native machine code from reading or corrupting another tenant's memory.** Executing untrusted tenant binaries requires separate hardware-enforced Ring-3/VMX privilege boundaries, per-tenant CR3 page tables, and active IOMMU DMA remapping (`Supports_Untrusted_Native_Code (Profile_Logical_Multi_Tenant) = False`).

---

## 2. Public-Internet & Untrusted Network Hardening

All externally reachable packet parsers and protocol engines (`Ethernet`, `ARP`, `IPv4`, `ICMP`, `UDP`, `TCP`) are implemented in `SPARK_Mode => On` and enforce:

- **Strict Header & Bounds Validation:** Rejects truncated frames, `IPv4` `IHL < 5`, `Total_Length < Header_Bytes`, `Total_Length > Frame_Len`, IPv4 fragmentation flags (`MF` or non-zero fragment offset), `UDP_Length` mismatches, `TCP` `Data_Offset < 5`, and illegal `SYN+FIN` flag combinations.
- **Mandatory Checksum Verification:** Verifies RFC 1071 IPv4, ICMP, UDP, and TCP pseudo-header checksums prior to state transitions.
- **Bounded Resource Tables & Timeouts:** All ARP caches (`16` entries), UDP listener tables (`8` ports), TCP connection tables (`12` TCBs, `4 KiB` bounded RX window per connection), and VirtIO descriptor rings are statically bounded at compile time. `TCP.Sweep_Timers` reclaims half-open `SYN_RECEIVED` (`5s`), `TIME_WAIT` (`2s`), and idle connections (`60s`).
- **DMA Hygiene:** VirtIO DMA completion indices from hardware are validated by `NakedCore.Drivers.Virtio.Split_Ring` before touching memory, and recycled RX/TX DMA buffers and released pool/arena/secondary-stack buffers are zeroized.

---

## 3. Cryptography & TLS Guidance

NakedCore contains **no custom cryptographic algorithms**. For encrypted internet traffic:
1. Deploy NakedCore appliances behind an established TLS-terminating reverse proxy or cloud load balancer, **or**
2. Integrate a formally verified or audited cryptographic library (such as `SPARKNaCl`, as demonstrated in the sibling `NakedKV` repository).
