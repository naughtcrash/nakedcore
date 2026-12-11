# Building Applications with NakedCore & NakedKV Integration Guide

## 1. Consuming NakedCore in a Standalone Application

Start from [`examples/template/`](../../examples/template/):

1. Reference `nakedcore.gpr` in your application's `.gpr` project file (via Git submodule, versioned archive, or `GPR_PROJECT_PATH`).
2. Write your application entry procedure in `SPARK_Mode => On`:

```ada
pragma SPARK_Mode (On);

with NakedCore.Boot;
with NakedCore.Drivers.Serial;

procedure App_Main
  with SPARK_Mode => On
is
begin
   NakedCore.Boot.Initialize (Emit_Banner => True);
   NakedCore.Drivers.Serial.Put_Line ("Custom bare-metal service online");
   NakedCore.Boot.Shutdown (Success => True);
end App_Main;
```

3. Build with only the profile and modules your service requires:

```bash
./tools/build_image.sh path/to/your_app.gpr yes \
  -XNAKEDCORE_PROFILE=networked \
  -XNC_MOD_MEMORY=true \
  -XNC_MOD_NETWORKING=true
```

This produces both:
- `your_app.elf` — Directly bootable via PVH (`qemu-system-x86_64 -kernel your_app.elf`)
- `your_app.iso` — Hybrid BIOS/UEFI Multiboot2 appliance image

---

## 2. Milestone 6 Plan: Integrating NakedCore into `NakedKV`

Per project isolation rules, the sibling `NakedKV` repository was inspected read-only and has not been modified. When integrating `NakedCore` (`v0.1.0+`) into `NakedKV` for Milestone 6:

1. **Add `NakedCore` as a versioned dependency** (submodule at `vendor/nakedcore` or `GPR_PROJECT_PATH` pointing to `nakedcore.gpr` with `-XNAKEDCORE_PROFILE=multitenant -XNC_MOD_MEMORY=true -XNC_MOD_MULTICORE=true -XNC_MOD_NETWORKING=true -XNC_MOD_TENANCY=true`).
2. **Replace duplicated foundation layers incrementally behind `NakedKV`'s existing 11-gate regression suite:**
   - Replace `NakedKV/runtime` and `NakedKV/tools/build_rts.sh` with `NakedCore/runtime` (immediately gaining SMP-safe per-core secondary stacks).
   - Replace `NakedKV/boot/multiboot2_entry.S`, `linker.ld`, and `NakedKV_Platform` / `NakedKV_Serial` / `NakedKV_X86_IO` with `NakedCore.Boot`, `NakedCore.CPU`, and `NakedCore.Drivers.Serial` (gaining dual PVH + Multiboot2 boot, PIT-calibrated monotonic TSC, and post-SMP `0x8000` `RO+NX` lockdown).
   - Replace `NakedKV_VirtIO_Net` and `NakedKV_Bare_Net`'s unverified Ethernet/ARP/IPv4/ICMP/TCP framing with `NakedCore.Drivers.Virtio.Net` (`Split_Ring`-verified) and `NakedCore.Networking.*` (`SPARK_Mode => On`), retaining `NakedKV`'s `Intel_E1000` driver (or upstreaming `Drivers.Intel_E1000` into `NakedCore`) and `NakedKV`'s RESP2/3 + `SPARKNaCl` authenticated/AEAD port handlers on `:6379/:6380/:6381`.
3. **Verification Gate before deleting legacy `NakedKV` files:** Ensure all `12,548` `NakedKV` host tests, `86/86` differential Redis tests, 2-node cluster replication tests, and 100% `GNATprove` VCs continue to pass identically.
