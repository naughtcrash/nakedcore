/*============================================================================
 * NakedCore Bare-Metal AArch64 Entry (ARMv8-A / QEMU virt)
 * - ARM64 Boot Protocol Header (0x644D5241) + Direct ELF64 Entry
 * - EL2 -> EL1 Drop, FP/SIMD Enable, BSS Clear
 * - 3-Level VMSAv8-64 4 KiB + 2 MiB + 1 GiB Strict W^X Page Tables (SCTLR.WXN)
 * - Unmapped NULL Page & Unmapped BSP/AP Hardware Stack Guard Pages
 * - VBAR_EL1 Exception & GIC Hardware IRQ Vector Table
 * - PSCI CPU_ON Secondary Core Entry & HVC/SMC Conduits
 *
 * Trusted Computing Base (TCB) — AArch64 Assembly Layer.
 *============================================================================*/

/* Page descriptor attribute masks (4 KiB granule, MAIR0=Device, MAIR1=Normal)
 *   PXN = bit 53 (0x0020_0000_0000_0000)
 *   UXN = bit 54 (0x0040_0000_0000_0000)
 *   AF  = bit 10 (0x400), SH=Inner(0x300), AP_RO=0x80, Attr1=0x04
 */
.set DESC_TABLE,        0x0000000000000003
.set L1_L2_MMIO_RW_NX,  0x0060000000000401
.set L1_L2_RAM_RW_NX,   0x0060000000000705
.set L3_CODE_RO_EXEC,   0x0040000000000787
.set L3_RODATA_RO_NX,   0x0060000000000787
.set L3_DATA_RW_NX,     0x0060000000000707

.set MAIR_EL1_VAL,      0x000000000000FF00
.set TCR_EL1_VAL,       0x0000000200803519

/*----------------------------------------------------------------------------
 * 1. ARM64 Linux/Bootloader Compatible 64-Byte Image Header
 *----------------------------------------------------------------------------*/
.section .boot.header, "ax"
.global _start
_start:
    b       _start_bsp                  /* code0 */
    .long   0                           /* code1 */
    .quad   0x00200000                  /* text_offset = 2 MiB */
    .quad   __image_size                /* effective image size */
    .quad   0x0000000A                  /* flags: LE, 4K pages */
    .quad   0                           /* res2 */
    .quad   0                           /* res3 */
    .quad   0                           /* res4 */
    .long   0x644D5241                  /* magic = "ARM\x64" */
    .long   0                           /* res5 */

/*----------------------------------------------------------------------------
 * 2. Primary Core (BSP) Entry
 *----------------------------------------------------------------------------*/
.section .boot.text, "ax"
.align 4
_start_bsp:
    /* Preserve FDT physical pointer passed in x0 */
    mov     x19, x0
    msr     daifset, #15

    bl      .Lensure_el1_and_simd

    /* Zero .bss (__bss_start .. __bss_end are 4 KiB aligned) */
    ldr     x1, =__bss_start
    ldr     x2, =__bss_end
1:
    cmp     x1, x2
    b.hs    2f
    str     xzr, [x1], #8
    b       1b
2:
    /* Save bootloader FDT physical address into .data */
    ldr     x1, =nc_fdt_phys_addr
    str     x19, [x1]

    /*------------------------------------------------------------------------
     * Build 3-Level Strict W^X Page Tables (0 .. 5 GiB Identity Map)
     *------------------------------------------------------------------------*/
    /* L1[0] (0 .. 1 GiB MMIO) -> boot_l2_mmio */
    ldr     x0, =boot_l1_pt
    ldr     x1, =boot_l2_mmio
    orr     x2, x1, #DESC_TABLE
    str     x2, [x0, #0]

    /* Populate boot_l2_mmio[0..511]:
     *   Entry 0 (0x0000_0000 .. 0x001F_FFFF): Unmapped NULL trap (0)
     *   Entries 1..511 (0x0020_0000 .. 0x3FFF_FFFF): Device-nGnRnE RW+NX
     */
    str     xzr, [x1, #0]
    mov     x3, #1                      /* index 1..511 */
    mov     x4, #0x00200000             /* physical address */
    ldr     x5, =L1_L2_MMIO_RW_NX
.Lmmio_loop:
    orr     x6, x4, x5
    str     x6, [x1, x3, lsl #3]
    add     x4, x4, #0x00200000
    add     x3, x3, #1
    cmp     x3, #512
    b.lo    .Lmmio_loop

    /* L1[1] (0x4000_0000 .. 0x7FFF_FFFF DRAM first 1 GiB) -> boot_l2_dram0 */
    ldr     x1, =boot_l2_dram0
    orr     x2, x1, #DESC_TABLE
    str     x2, [x0, #8]

    /* L1[2..4] (0x8000_0000 .. 0x1_3FFF_FFFF high DRAM up to 4 GiB total):
     * 1 GiB Normal WBWA RW+NX block descriptors
     */
    ldr     x5, =L1_L2_RAM_RW_NX
    mov     x4, #0x80000000
    orr     x6, x4, x5
    str     x6, [x0, #16]
    mov     x4, #0xC0000000
    orr     x6, x4, x5
    str     x6, [x0, #24]
    mov     x4, #0x100000000
    orr     x6, x4, x5
    str     x6, [x0, #32]

    /* Bind boot_l2_dram0[0..7] (0x4000_0000 .. 0x40FF_FFFF, first 16 MiB DRAM)
     * to 8 x 4 KiB L3 Page Tables (boot_l3_pt0..7) for fine-grained W^X!
     */
    ldr     x2, =boot_l3_pt0
    mov     x3, #0
.Lbind_l3:
    orr     x6, x2, #DESC_TABLE
    str     x6, [x1, x3, lsl #3]
    add     x2, x2, #4096
    add     x3, x3, #1
    cmp     x3, #8
    b.lo    .Lbind_l3

    /* Fill boot_l2_dram0[8..511] (0x4100_0000 .. 0x7FFF_FFFF) with 2 MiB RW+NX RAM */
    mov     x3, #8
    mov     x4, #0x41000000
    ldr     x5, =L1_L2_RAM_RW_NX
.Ldram_l2_loop:
    orr     x6, x4, x5
    str     x6, [x1, x3, lsl #3]
    add     x4, x4, #0x00200000
    add     x3, x3, #1
    cmp     x3, #512
    b.lo    .Ldram_l2_loop

    /* Populate 4096 x 4 KiB L3 PTEs in boot_l3_pt0..7 (0x4000_0000 .. 0x40FF_FFFF) */
    ldr     x1, =boot_l3_pt0
    mov     x3, #0                      /* Page index 0 .. 4095 */
    mov     x4, #0x40000000             /* Physical page address */
    ldr     x7,  =__bsp_guard_page
    ldr     x8,  =__ap_guard_page
    ldr     x9,  =__rx_start
    ldr     x10, =__rx_end
    ldr     x11, =__ro_start
    ldr     x12, =__ro_end
    ldr     x13, =L3_CODE_RO_EXEC
    ldr     x14, =L3_RODATA_RO_NX
    ldr     x15, =L3_DATA_RW_NX

.Ll3_loop:
    /* 1. Unmapped Hardware Stack Guard Pages */
    cmp     x4, x7
    b.eq    .Ll3_unmapped
    cmp     x4, x8
    b.eq    .Ll3_unmapped

    /* 2. Kernel Code (__rx_start .. __rx_end): EL1 Read-Only + Executable */
    cmp     x4, x9
    b.lo    .Ll3_rw_nx
    cmp     x4, x10
    b.lo    .Ll3_ro_exec

    /* 3. Kernel Constants (__ro_start .. __ro_end): EL1 Read-Only + NX */
    cmp     x4, x11
    b.lo    .Ll3_rw_nx
    cmp     x4, x12
    b.lo    .Ll3_ro_nx

.Ll3_rw_nx:
    orr     x6, x4, x15
    b       .Ll3_store

.Ll3_ro_exec:
    orr     x6, x4, x13
    b       .Ll3_store

.Ll3_ro_nx:
    orr     x6, x4, x14
    b       .Ll3_store

.Ll3_unmapped:
    mov     x6, xzr

.Ll3_store:
    str     x6, [x1, x3, lsl #3]
    add     x4, x4, #4096
    add     x3, x3, #1
    cmp     x3, #4096
    b.lo    .Ll3_loop

    /* Enable MMU, Caches, WXN, and VBAR_EL1 on BSP */
    bl      .Lenable_mmu_and_vectors

    /* Set 512 KiB BSP Stack & Jump to GNAT main */
    ldr     x0, =bsp_stack_top
    and     sp, x0, #~15

    mov     x0, #0
    mov     x1, #0
    mov     x2, #0
    bl      main

.Lhalt_bsp:
    msr     daifset, #15
    wfi
    b       .Lhalt_bsp

/*----------------------------------------------------------------------------
 * 3. Secondary Core (AP) PSCI CPU_ON Entry (x0 = Logical Core_ID)
 *----------------------------------------------------------------------------*/
.global _ap_psci_entry
.align 4
_ap_psci_entry:
    mov     x19, x0                     /* x19 = Core_ID (1 .. 15) */
    msr     daifset, #15

    bl      .Lensure_el1_and_simd
    bl      .Lenable_mmu_and_vectors

    /* Compute dedicated 32 KiB per-core stack: ap_stacks_base + Core_ID * 32768 */
    ldr     x1, =ap_stacks_base
    lsl     x2, x19, #15
    add     x1, x1, x2
    and     sp, x1, #~15

    mov     x0, x19
    bl      nakedcore_aarch64_ap_entry

1:
    msr     daifset, #15
    wfi
    b       1b

/*----------------------------------------------------------------------------
 * 4. Shared EL1 Transition & MMU Activation Subroutines
 *----------------------------------------------------------------------------*/
.Lensure_el1_and_simd:
    mrs     x1, CurrentEL
    lsr     x1, x1, #2
    and     x1, x1, #3
    cmp     x1, #2
    b.ne    1f

    /* Running in EL2: configure EL1 timers, AArch64 EL1, and ERET to EL1h */
    mov     x2, #3
    msr     cnthctl_el2, x2
    msr     cntvoff_el2, xzr
    mov     x2, #(1 << 31)              /* HCR_EL2.RW = 1 (AArch64 EL1) */
    msr     hcr_el2, x2
    msr     cptr_el2, xzr
    mov     x2, #0x3C5                  /* Mask DAIF, target EL1h */
    msr     spsr_el2, x2
    msr     elr_el2, x30
    isb
    eret

1:
    msr     spsel, #1
    mov     x2, #(3 << 20)              /* CPACR_EL1.FPEN = 0b11 */
    msr     cpacr_el1, x2
    isb
    ret

.Lenable_mmu_and_vectors:
    ldr     x1, =vector_table_el1
    msr     vbar_el1, x1

    ldr     x1, =MAIR_EL1_VAL
    msr     mair_el1, x1

    ldr     x1, =TCR_EL1_VAL
    msr     tcr_el1, x1

    ldr     x1, =boot_l1_pt
    msr     ttbr0_el1, x1
    dsb     ish
    isb

    tlbi    vmalle1
    dsb     ish
    isb

    /* Enable SCTLR_EL1: M (0) | C (2) | SA (3) | I (12) | WXN (19) */
    mrs     x1, sctlr_el1
    ldr     x2, =((1 << 0) | (1 << 2) | (1 << 3) | (1 << 12) | (1 << 19))
    orr     x1, x1, x2
    bic     x1, x1, #(1 << 1)           /* Clear strict unaligned-access trap A */
    msr     sctlr_el1, x1
    dsb     ish
    isb
    ret

/*----------------------------------------------------------------------------
 * 5. PSCI HVC and SMC Call Conduits (ARM DEN0022D SMCCC)
 *----------------------------------------------------------------------------*/
.global nc_psci_hvc
nc_psci_hvc:
    hvc     #0
    ret

.global nc_psci_smc
nc_psci_smc:
    smc     #0
    ret

/*----------------------------------------------------------------------------
 * 6. EL1 Exception & Hardware IRQ Vector Table (2 KiB Aligned)
 *----------------------------------------------------------------------------*/
.align 11
.global vector_table_el1
vector_table_el1:
    /* Current EL with SP0 */
    b       .Lvec_sync
    .balign 0x80
    b       .Lvec_irq
    .balign 0x80
    b       .Lvec_fiq
    .balign 0x80
    b       .Lvec_serror

    /* Current EL with SPx (active Ring-0/EL1h execution) */
    .balign 0x80
    b       .Lvec_sync
    .balign 0x80
    b       .Lvec_irq
    .balign 0x80
    b       .Lvec_fiq
    .balign 0x80
    b       .Lvec_serror

    /* Lower EL (AArch64) */
    .balign 0x80
    b       .Lvec_sync
    .balign 0x80
    b       .Lvec_irq
    .balign 0x80
    b       .Lvec_fiq
    .balign 0x80
    b       .Lvec_serror

    /* Lower EL (AArch32) */
    .balign 0x80
    b       .Lvec_sync
    .balign 0x80
    b       .Lvec_irq
    .balign 0x80
    b       .Lvec_fiq
    .balign 0x80
    b       .Lvec_serror

.Lvec_sync:
    msr     daifset, #15
    mrs     x0, esr_el1
    mrs     x1, elr_el1
    mrs     x2, far_el1
    mov     x3, #0
    bl      nakedcore_aarch64_exception_report
1:  wfi
    b       1b

.Lvec_fiq:
    msr     daifset, #15
    mrs     x0, esr_el1
    mrs     x1, elr_el1
    mrs     x2, far_el1
    mov     x3, #2
    bl      nakedcore_aarch64_exception_report
1:  wfi
    b       1b

.Lvec_serror:
    msr     daifset, #15
    mrs     x0, esr_el1
    mrs     x1, elr_el1
    mrs     x2, far_el1
    mov     x3, #3
    bl      nakedcore_aarch64_exception_report
1:  wfi
    b       1b

.Lvec_irq:
    sub     sp, sp, #176
    stp     x0,  x1,  [sp, #0]
    stp     x2,  x3,  [sp, #16]
    stp     x4,  x5,  [sp, #32]
    stp     x6,  x7,  [sp, #48]
    stp     x8,  x9,  [sp, #64]
    stp     x10, x11, [sp, #80]
    stp     x12, x13, [sp, #96]
    stp     x14, x15, [sp, #112]
    stp     x16, x17, [sp, #128]
    stp     x18, x29, [sp, #144]
    str     x30,      [sp, #160]

    bl      nakedcore_aarch64_irq_handler

    ldr     x30,      [sp, #160]
    ldp     x18, x29, [sp, #144]
    ldp     x16, x17, [sp, #128]
    ldp     x14, x15, [sp, #112]
    ldp     x12, x13, [sp, #96]
    ldp     x10, x11, [sp, #80]
    ldp     x8,  x9,  [sp, #64]
    ldp     x6,  x7,  [sp, #48]
    ldp     x4,  x5,  [sp, #32]
    ldp     x2,  x3,  [sp, #16]
    ldp     x0,  x1,  [sp, #0]
    add     sp, sp, #176
    eret

/*----------------------------------------------------------------------------
 * 7. Boot Globals (.data) & Guarded Stacks / Page Tables (.bss)
 *----------------------------------------------------------------------------*/
.section .data
.align 8
.global nc_fdt_phys_addr
nc_fdt_phys_addr:
    .quad   0

.section .bss
/* Unmapped 4 KiB Hardware Guard Page below BSP Stack */
.align 12
.global __bsp_guard_page
__bsp_guard_page:
    .skip   4096

/* 512 KiB Bootstrap Processor Stack (Core 0) */
.align 12
bsp_stack_bottom:
    .skip   524288
bsp_stack_top:

/* Unmapped 4 KiB Hardware Guard Page below AP Stack Arena */
.align 12
.global __ap_guard_page
__ap_guard_page:
    .skip   4096

/* 16 x 32 KiB Dedicated Per-Core Application Processor Stacks */
.align 12
.global ap_stacks_base
ap_stacks_base:
    .skip   (16 * 32768)

/* VMSAv8-64 Page Tables: L1 + L2_MMIO + L2_DRAM0 + 8 x L3 (44 KiB) */
.align 12
boot_l1_pt:
    .skip   4096
boot_l2_mmio:
    .skip   4096
boot_l2_dram0:
    .skip   4096
boot_l3_pt0:
    .skip   4096
boot_l3_pt1:
    .skip   4096
boot_l3_pt2:
    .skip   4096
boot_l3_pt3:
    .skip   4096
boot_l3_pt4:
    .skip   4096
boot_l3_pt5:
    .skip   4096
boot_l3_pt6:
    .skip   4096
boot_l3_pt7:
    .skip   4096
