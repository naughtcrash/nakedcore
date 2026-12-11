/*============================================================================
 * NakedCore Bare-Metal AArch64 Linker Script (QEMU virt / ARMv8-A)
 * Loads at physical 0x4020_0000 (2 MiB above DRAM base 0x4000_0000 so QEMU's
 * DTB at 0x4000_0000 is preserved untouched).
 * Strict 4 KiB-aligned W^X PT_LOAD segments: RX (5), RO (4), RW (6)
 *============================================================================*/
ENTRY(_start)
OUTPUT_FORMAT(elf64-littleaarch64)
OUTPUT_ARCH(aarch64)

PHDRS
{
    rx   PT_LOAD FLAGS(5); /* PF_R | PF_X */
    ro   PT_LOAD FLAGS(4); /* PF_R        */
    rw   PT_LOAD FLAGS(6); /* PF_R | PF_W */
}

SECTIONS
{
    /* Load image at physical 0x4020_0000 (DRAM_BASE + 2 MiB) */
    . = 0x40200000;
    __kernel_phys_start = .;
    __rx_start = .;

    .boot : ALIGN(4096)
    {
        KEEP(*(.boot.header))
        KEEP(*(.boot.text))
    } :rx

    .text : ALIGN(4096)
    {
        __text_start = .;
        *(.text .text.*)
        . = ALIGN(4096);
        __text_end = .;
    } :rx
    __rx_end = .;

    /* Read-Only Constants (AP=RO, UXN=1, PXN=1) */
    .rodata : ALIGN(4096)
    {
        __ro_start = .;
        *(.rodata .rodata.*)
        . = ALIGN(4096);
        __ro_end = .;
    } :ro

    /* Mutable Data & BSS (AP=RW, UXN=1, PXN=1) */
    .data : ALIGN(4096)
    {
        __rw_start = .;
        *(.data .data.*)
        . = ALIGN(4096);
    } :rw

    .bss : ALIGN(4096)
    {
        __bss_start = .;
        *(.bss .bss.*)
        *(COMMON)
        . = ALIGN(4096);
        __bss_end = .;
    } :rw

    . = ALIGN(4096);
    __rw_end = .;
    __kernel_phys_end = .;
    __image_size = __kernel_phys_end - __kernel_phys_start;

    /DISCARD/ :
    {
        *(.comment)
        *(.note*)
        *(.eh_frame*)
    }
}
