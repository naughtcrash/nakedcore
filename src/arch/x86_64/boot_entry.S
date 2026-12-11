/*============================================================================
 * NakedCore Bare-Metal x86-64 Entry, Dual Multiboot2 + PVH Boot,
 * W^X 4 KiB + 2 MiB Page Tables, Stack Guard Pages, Full IDT Exception/IRQ
 * Stubs, and SMP Application Processor Trampoline.
 *
 * Trusted Computing Base (TCB) — Assembly Layer.
 *============================================================================*/

.set MB2_MAGIC,             0xE85250D6
.set MB2_ARCH_I386,         0
.set MB2_HDR_LEN,           (mb2_header_end - mb2_header_start)
.set MB2_CHECKSUM,          -(MB2_MAGIC + MB2_ARCH_I386 + MB2_HDR_LEN)

.set PVH_NOTE_PHYS32_ENTRY, 18
.set PVH_BOOT_MAGIC,        0x336EC578

.set AP_TRAMP_BASE,         0x8000
.set AP_MBOX_CR3,           0x7F00
.set AP_MBOX_RSP,           0x7F08
.set AP_MBOX_CORE_ID,       0x7F10
.set AP_MBOX_READY,         0x7F18
.set AP_MBOX_ENTRY,         0x7F20
.set AP_MBOX_EFER,          0x7F28

/*----------------------------------------------------------------------------
 * 1. Multiboot2 Header (within first 32 KiB of image)
 *----------------------------------------------------------------------------*/
.section .multiboot2, "a"
.align 8
mb2_header_start:
    .long MB2_MAGIC
    .long MB2_ARCH_I386
    .long MB2_HDR_LEN
    .long MB2_CHECKSUM

    /* End tag (type=0, flags=0, size=8) */
    .word 0
    .word 0
    .long 8
mb2_header_end:

/*----------------------------------------------------------------------------
 * 2. Xen / QEMU / Firecracker PVH Direct-Boot ELF Note
 *----------------------------------------------------------------------------*/
.section .note.Xen, "a", @note
.align 4
    .long 4                         /* namesz = sizeof("Xen\0") */
    .long 4                         /* descsz = sizeof(uint32_t) */
    .long PVH_NOTE_PHYS32_ENTRY     /* XEN_ELFNOTE_PHYS32_ENTRY = 18 */
    .asciz "Xen"
    .align 4
    .long _pvh_start

/*----------------------------------------------------------------------------
 * 3. 32-Bit Protected-Mode Entry (PVH and Multiboot2)
 *----------------------------------------------------------------------------*/
.section .boot.text, "ax"
.code32
.global _pvh_start
_pvh_start:
    cli
    cld
    movl $PVH_BOOT_MAGIC, %eax
    /* %ebx already holds physical address of hvm_start_info */
    jmp _start_common

.global _start
_start:
    cli
    cld
    /* %eax holds 0x36D76289, %ebx holds Multiboot2 info structure */

_start_common:
    movl %eax, nc_boot_magic
    movl $0,   nc_boot_magic + 4
    movl %ebx, nc_boot_info_addr
    movl $0,   nc_boot_info_addr + 4

    movl $bsp_stack_top, %esp

    /* Zero .bss explicitly (PVH loaders may not pre-zero all BSS pages) */
    movl $__bss_start, %edi
    movl $__bss_end, %ecx
    subl %edi, %ecx
    shrl $2, %ecx
    xorl %eax, %eax
    rep stosl

    /* Re-establish stack pointer after BSS zeroing */
    movl $bsp_stack_top, %esp

    /* Detect Hardware NX (Execute-Disable) Bit via CPUID 0x80000001 EDX[20] */
    movl $0x80000000, %eax
    cpuid
    xorl %esi, %esi                 /* %esi = NX high-dword PTE mask */
    movl $0x00000100, %ebp          /* %ebp = EFER.LME (bit 8) */
    cmpl $0x80000001, %eax
    jb   .Lno_nx
    movl $0x80000001, %eax
    cpuid
    testl $(1 << 20), %edx
    jz   .Lno_nx
    movl $0x80000000, %esi          /* NX bit 63 in high 32-bit half */
    orl  $0x00000800, %ebp          /* EFER.NXE (bit 11) */
    movl $1, nc_hw_nx_enabled
.Lno_nx:
    movl %ebp, ap_efer_mask_cached

    /* PML4[0] -> boot_pdpt (Present | RW = 0x03) */
    movl $boot_pdpt, %eax
    orl  $0x03, %eax
    movl %eax, boot_pml4

    /* PDPT[0..3] -> boot_pd0..3 (0 .. 4 GiB) */
    movl $boot_pd0, %eax
    orl  $0x03, %eax
    movl %eax, boot_pdpt + 0

    movl $boot_pd1, %eax
    orl  $0x03, %eax
    movl %eax, boot_pdpt + 8

    movl $boot_pd2, %eax
    orl  $0x03, %eax
    movl %eax, boot_pdpt + 16

    movl $boot_pd3, %eax
    orl  $0x03, %eax
    movl %eax, boot_pdpt + 24

    /* Fill 2048 x 2 MiB PDEs across boot_pd0..3 with NX on RAM & MMIO:
     *   0.0 .. 3.0 GiB (PDEs 0..1535):    WB RAM (0x83 | NX)
     *   3.0 .. 4.0 GiB (PDEs 1536..2047): Uncached MMIO (0x9B | NX) for PCI/APIC/IOMMU
     */
    movl $boot_pd0, %edi
    xorl %ebx, %ebx
    xorl %ecx, %ecx
1:
    movl %ebx, %eax
    cmpl $1536, %ecx
    jb   2f
    orl  $0x9B, %eax                /* 3.0..4.0 GiB: PCD | PWT | PS | RW | P */
    jmp  3f
2:
    orl  $0x83, %eax                /* 0.0..3.0 GiB: PS | RW | P */
3:
    movl %eax, (%edi)
    movl %esi, 4(%edi)              /* NX=1 */
    addl $0x00200000, %ebx
    addl $8, %edi
    incl %ecx
    cmpl $2048, %ecx
    jb   1b

    /* Override PD0[0..7] (first 16 MiB: 0x0000_0000 .. 0x00FF_FFFF) with
     * 8 x 4 KiB Page Tables (boot_pt0..7) to enforce per-page hardware W^X,
     * unmapped NULL guard page (0x0), and unmapped Stack Guard Pages.
     */
    movl $boot_pt0, %edx
    movl $boot_pd0, %edi
    xorl %ecx, %ecx
.Lbind_pts:
    movl %edx, %eax
    orl  $0x03, %eax
    movl %eax, (%edi)
    movl $0,   4(%edi)
    addl $4096, %edx
    addl $8, %edi
    incl %ecx
    cmpl $8, %ecx
    jb   .Lbind_pts

    /* Populate 4096 x 4 KiB PTEs in boot_pt0..7 (0 .. 16 MiB) */
    movl $boot_pt0, %edi
    xorl %ebx, %ebx                 /* Physical page address */
    xorl %ecx, %ecx                 /* Page index 0 .. 4095 */
.Lpt_loop:
    /* 1. Page 0 (0x0000_0000): Unmapped NULL dereference trap */
    testl %ebx, %ebx
    jz   .Lpte_unmapped

    /* 2. Hardware Stack Guard Pages: Unmapped */
    cmpl $__bsp_guard_page, %ebx
    je   .Lpte_unmapped
    cmpl $__ap_guard_page, %ebx
    je   .Lpte_unmapped

    /* 3. AP Trampoline Page (0x0000_8000): RWX only until SMP boot completes */
    cmpl $0x00008000, %ebx
    je   .Lpte_rwx_tramp

    /* 4. Kernel Code (__rx_start .. __rx_end): Read-Only + Exec (RW=0, NX=0) */
    cmpl $__rx_start, %ebx
    jb   .Lpte_rw_nx
    cmpl $__rx_end, %ebx
    jb   .Lpte_ro_exec

    /* 5. Kernel Read-Only Data (__ro_start .. __ro_end): Read-Only + NX (RW=0, NX=1) */
    cmpl $__ro_start, %ebx
    jb   .Lpte_rw_nx
    cmpl $__ro_end, %ebx
    jb   .Lpte_ro_nx

.Lpte_rw_nx:
    movl %ebx, %eax
    orl  $0x03, %eax
    movl %eax, (%edi)
    movl %esi, 4(%edi)
    jmp  .Lpte_next

.Lpte_ro_exec:
    movl %ebx, %eax
    orl  $0x01, %eax
    movl %eax, (%edi)
    movl $0,   4(%edi)
    jmp  .Lpte_next

.Lpte_ro_nx:
    movl %ebx, %eax
    orl  $0x01, %eax
    movl %eax, (%edi)
    movl %esi, 4(%edi)
    jmp  .Lpte_next

.Lpte_rwx_tramp:
    movl %ebx, %eax
    orl  $0x03, %eax
    movl %eax, (%edi)
    movl $0,   4(%edi)
    jmp  .Lpte_next

.Lpte_unmapped:
    movl $0, (%edi)
    movl $0, 4(%edi)

.Lpte_next:
    addl $4096, %ebx
    addl $8, %edi
    incl %ecx
    cmpl $4096, %ecx
    jb   .Lpt_loop

    /* Configure CR0 for FPU/SSE: clear EM (bit 2), set MP (bit 1) */
    movl %cr0, %eax
    andl $~(1 << 2), %eax
    orl  $(1 << 1), %eax
    movl %eax, %cr0

    /* Configure CR4: PAE (bit 5) | OSFXSR (bit 9) | OSXMMEXCPT (bit 10) */
    movl %cr4, %eax
    orl  $((1 << 5) | (1 << 9) | (1 << 10)), %eax
    movl %eax, %cr4

    /* Load CR3 */
    movl $boot_pml4, %eax
    movl %eax, %cr3

    /* Enable IA32_EFER.LME (bit 8) and IA32_EFER.NXE (bit 11 if supported) */
    movl $0xC0000080, %ecx
    rdmsr
    orl  %ebp, %eax
    wrmsr

    /* Enable Paging (PG = bit 31) and Ring-0 Write-Protect (WP = bit 16) in CR0 */
    movl %cr0, %eax
    orl  $((1 << 31) | (1 << 16)), %eax
    movl %eax, %cr0

    lgdt gdt64_desc
    ljmp $0x08, $long_mode_entry_64

/*----------------------------------------------------------------------------
 * 4. 64-Bit Long Mode Entry (BSP / Core 0)
 *----------------------------------------------------------------------------*/
.code64
long_mode_entry_64:
    movw $0x10, %ax
    movw %ax, %ds
    movw %ax, %es
    movw %ax, %ss
    xorw %ax, %ax
    movw %ax, %fs
    movw %ax, %gs

    leaq bsp_stack_top(%rip), %rsp
    andq $-16, %rsp

    leaq boot_pml4(%rip), %rax
    movq %rax, nc_boot_pml4_phys(%rip)

    movl ap_efer_mask_cached(%rip), %eax
    movq %rax, (AP_MBOX_EFER)

    /* Invoke GNAT-generated main (calls adainit + application procedure) */
    xorl %edi, %edi
    xorl %esi, %esi
    xorl %edx, %edx
    call main

.Lhalt_bsp:
    cli
    hlt
    jmp .Lhalt_bsp

/*----------------------------------------------------------------------------
 * 5. Post-SMP Trampoline W^X Lockdown Helper
 *    Remaps 0x0000_8000 (boot_pt0[8]) from RWX to Read-Only + NX!
 *----------------------------------------------------------------------------*/
.global nc_lock_trampoline_ro_nx
nc_lock_trampoline_ro_nx:
    movl $0x00008001, boot_pt0 + (8 * 8)(%rip)
    movl nc_hw_nx_enabled(%rip), %eax
    shll $31, %eax
    movl %eax, boot_pt0 + (8 * 8) + 4(%rip)
    movq $0x00008000, %rax
    invlpg (%rax)
    ret

/*----------------------------------------------------------------------------
 * 6. SMP Application Processor (AP) Trampoline (16-bit -> 32-bit -> 64-bit)
 *----------------------------------------------------------------------------*/
.align 16
.global ap_trampoline_start
.global ap_trampoline_end

.code16
ap_trampoline_start:
    cli
    cld
    xorw %ax, %ax
    movw %ax, %ds
    movw %ax, %es
    movw %ax, %ss

    lgdt (AP_TRAMP_BASE + (ap_gdt_desc - ap_trampoline_start))

    movl %cr0, %eax
    orl  $0x00000003, %eax
    andl $~(1 << 2), %eax
    movl %eax, %cr0

    .byte 0x66, 0xEA
    .long (AP_TRAMP_BASE + (ap_pm32 - ap_trampoline_start))
    .word 0x08

.code32
ap_pm32:
    movw $0x10, %ax
    movw %ax, %ds
    movw %ax, %es
    movw %ax, %ss

    movl %cr4, %eax
    orl  $((1 << 5) | (1 << 9) | (1 << 10)), %eax
    movl %eax, %cr4

    movl $0xC0000080, %ecx
    rdmsr
    orl  (AP_MBOX_EFER), %eax
    wrmsr

    movl (AP_MBOX_CR3), %eax
    movl %eax, %cr3

    movl %cr0, %eax
    orl  $((1 << 31) | (1 << 16)), %eax
    movl %eax, %cr0

    ljmp $0x18, $(AP_TRAMP_BASE + (ap_lm64 - ap_trampoline_start))

.code64
ap_lm64:
    movabsq $gdt64_desc, %rax
    lgdt (%rax)

    movw $0x10, %ax
    movw %ax, %ds
    movw %ax, %es
    movw %ax, %ss
    xorw %ax, %ax
    movw %ax, %fs
    movw %ax, %gs

    movq (AP_MBOX_RSP), %rsp
    andq $-16, %rsp

    /* Reload canonical 64-bit Ring-0 CS selector 0x08 in gdt64 before sti/iretq */
    pushq $0x08
    movabsq $.Lap_cs_reloaded, %rcx
    pushq %rcx
    lretq
.Lap_cs_reloaded:
    movq (AP_MBOX_CORE_ID), %rdi
    movq (AP_MBOX_ENTRY), %rax

    mfence
    movq $1, (AP_MBOX_READY)
    mfence

    call *%rax

1:
    cli
    hlt
    jmp 1b

.align 8
ap_gdt:
    .quad 0x0000000000000000
    .quad 0x00CF9A000000FFFF
    .quad 0x00CF92000000FFFF
    .quad 0x00AF9A000000FFFF
ap_gdt_end:

ap_gdt_desc:
    .word (ap_gdt_end - ap_gdt - 1)
    .long (AP_TRAMP_BASE + (ap_gdt - ap_trampoline_start))

ap_trampoline_end:

/*----------------------------------------------------------------------------
 * 7. 64-Bit CPU Exception Vectors (0..31) & APIC IRQ/IPI/Spurious Stubs
 *----------------------------------------------------------------------------*/
.code64

.macro ISR_NOERR vec
.align 16
isr_vec_\vec:
    pushq $0
    pushq $\vec
    jmp isr_common_exception
.endm

.macro ISR_ERR vec
.align 16
isr_vec_\vec:
    pushq $\vec
    jmp isr_common_exception
.endm

ISR_NOERR 0
ISR_NOERR 1
ISR_NOERR 2
ISR_NOERR 3
ISR_NOERR 4
ISR_NOERR 5
ISR_NOERR 6
ISR_NOERR 7
ISR_ERR   8
ISR_NOERR 9
ISR_ERR   10
ISR_ERR   11
ISR_ERR   12
ISR_ERR   13
ISR_ERR   14
ISR_NOERR 15
ISR_NOERR 16
ISR_ERR   17
ISR_NOERR 18
ISR_NOERR 19
ISR_NOERR 20
ISR_ERR   21
ISR_NOERR 22
ISR_NOERR 23
ISR_NOERR 24
ISR_NOERR 25
ISR_NOERR 26
ISR_NOERR 27
ISR_NOERR 28
ISR_ERR   29
ISR_ERR   30
ISR_NOERR 31

isr_common_exception:
    cli
    /* Stack on entry here: [0]=Vector, [8]=Error_Code, [16]=RIP, [24]=CS, [32]=RFLAGS, [40]=RSP */
    movq 0(%rsp),  %rdi             /* Arg 1: Vector */
    movq 8(%rsp),  %rsi             /* Arg 2: Error_Code */
    movq 16(%rsp), %rdx             /* Arg 3: Faulting RIP */
    movq 40(%rsp), %rcx             /* Arg 4: Faulting RSP */
    movq %cr2,     %r8              /* Arg 5: CR2 (page fault address) */
    andq $-16, %rsp
    call nakedcore_x86_exception_report
1:
    cli
    hlt
    jmp 1b

/* Vector 239 (0xEF): Local APIC Timer Interrupt */
.global isr_lapic_timer
.align 16
isr_lapic_timer:
    pushq %rax
    lock incq nc_lapic_timer_ticks(%rip)
    movq nc_lapic_mmio_base(%rip), %rax
    movl $0, 0xB0(%rax)             /* LAPIC EOI */
    popq %rax
    iretq

/* Vector 240 (0xF0): Interprocessor Interrupt (IPI) Wakeup */
.global isr_ipi_wakeup
.align 16
isr_ipi_wakeup:
    pushq %rax
    lock incq nc_ipi_received_count(%rip)
    movq nc_lapic_mmio_base(%rip), %rax
    movl $0, 0xB0(%rax)             /* LAPIC EOI */
    popq %rax
    iretq

/* Vector 255 (0xFF): Spurious APIC Interrupt (no EOI per Intel SDM) */
.global isr_spurious_apic
.align 16
isr_spurious_apic:
    iretq

/*----------------------------------------------------------------------------
 * 8. Exception Stub Address Table (.rodata)
 *----------------------------------------------------------------------------*/
.section .rodata
.align 8
.global nc_exception_isr_table
nc_exception_isr_table:
    .quad isr_vec_0,  isr_vec_1,  isr_vec_2,  isr_vec_3
    .quad isr_vec_4,  isr_vec_5,  isr_vec_6,  isr_vec_7
    .quad isr_vec_8,  isr_vec_9,  isr_vec_10, isr_vec_11
    .quad isr_vec_12, isr_vec_13, isr_vec_14, isr_vec_15
    .quad isr_vec_16, isr_vec_17, isr_vec_18, isr_vec_19
    .quad isr_vec_20, isr_vec_21, isr_vec_22, isr_vec_23
    .quad isr_vec_24, isr_vec_25, isr_vec_26, isr_vec_27
    .quad isr_vec_28, isr_vec_29, isr_vec_30, isr_vec_31

/*----------------------------------------------------------------------------
 * 9. Kernel 64-Bit GDT & Boot Globals (.data — RW=1, NX=1)
 *----------------------------------------------------------------------------*/
.section .data
.align 16
gdt64:
    .quad 0x0000000000000000
    .quad 0x00AF9B000000FFFF        /* 0x08: 64-bit Ring-0 Code */
    .quad 0x00CF93000000FFFF        /* 0x10: 64-bit Ring-0 Data */
gdt64_end:

.align 8
gdt64_desc:
    .word (gdt64_end - gdt64 - 1)
    .quad gdt64

.align 8
.global nc_boot_magic
nc_boot_magic:
    .quad 0

.global nc_boot_info_addr
nc_boot_info_addr:
    .quad 0

.global nc_boot_pml4_phys
nc_boot_pml4_phys:
    .quad 0

.global nc_lapic_mmio_base
nc_lapic_mmio_base:
    .quad 0xFEE00000

.global nc_lapic_timer_ticks
nc_lapic_timer_ticks:
    .quad 0

.global nc_ipi_received_count
nc_ipi_received_count:
    .quad 0

.global nc_hw_nx_enabled
nc_hw_nx_enabled:
    .long 0

ap_efer_mask_cached:
    .long 0x00000100

/*----------------------------------------------------------------------------
 * 10. Guarded Stacks & W^X Page Tables (.bss — RW=1, NX=1)
 *----------------------------------------------------------------------------*/
.section .bss
/* Unmapped 4 KiB Hardware Guard Page below BSP Stack */
.align 4096
.global __bsp_guard_page
__bsp_guard_page:
    .skip 4096

/* 512 KiB Bootstrap Processor Stack (Core 0) */
.align 4096
bsp_stack_bottom:
    .skip 524288
bsp_stack_top:

/* Unmapped 4 KiB Hardware Guard Page below AP Stack Arena */
.align 4096
.global __ap_guard_page
__ap_guard_page:
    .skip 4096

/* 16 x 32 KiB Dedicated Per-Core Application Processor Stacks */
.align 4096
.global ap_stacks_base
ap_stacks_base:
    .skip (16 * 32768)

/* Page Tables: PML4 + PDPT + PD0..3 + PT0..7 + 4 Dynamic High-Memory PDPT/PDs */
.align 4096
.global boot_pml4
boot_pml4:
    .skip 4096
.global boot_pdpt
boot_pdpt:
    .skip 4096
.global boot_pd0
boot_pd0:
    .skip 4096
.global boot_pd1
boot_pd1:
    .skip 4096
.global boot_pd2
boot_pd2:
    .skip 4096
.global boot_pd3
boot_pd3:
    .skip 4096
boot_pt0:
    .skip 4096
boot_pt1:
    .skip 4096
boot_pt2:
    .skip 4096
boot_pt3:
    .skip 4096
boot_pt4:
    .skip 4096
boot_pt5:
    .skip 4096
boot_pt6:
    .skip 4096
boot_pt7:
    .skip 4096
.global extra_pt_pool
extra_pt_pool:
    .skip (16 * 4096)
