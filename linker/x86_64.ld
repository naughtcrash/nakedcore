/*============================================================================
 * NakedCore Bare-Metal x86-64 Linker Script
 * Supports both Multiboot2 (BIOS/UEFI GRUB2) and PVH ELF Note (direct -kernel)
 * Strict 4 KiB-aligned W^X PT_LOAD segments: RX (5), RO (4), RW (6)
 *============================================================================*/
ENTRY(_start)
OUTPUT_FORMAT(elf64-x86-64)
OUTPUT_ARCH(i386:x86-64)

PHDRS
{
    rx   PT_LOAD FLAGS(5); /* PF_R | PF_X */
    ro   PT_LOAD FLAGS(4); /* PF_R        */
    note PT_NOTE FLAGS(4); /* PVH Note    */
    rw   PT_LOAD FLAGS(6); /* PF_R | PF_W */
}

SECTIONS
{
    /* Load image at physical 1 MiB */
    . = 1M;
    __kernel_phys_start = .;
    __rx_start = .;

    .boot : ALIGN(16)
    {
        KEEP(*(.multiboot2))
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

    /* Read-Only Data + PVH Direct-Boot Note (RW=0, NX=1) */
    . = ALIGN(4096);
    __ro_start = .;

    .note.Xen : ALIGN(4)
    {
        KEEP(*(.note.Xen))
    } :ro :note

    .rodata : ALIGN(64)
    {
        *(.rodata .rodata.*)
        . = ALIGN(4096);
    } :ro
    __ro_end = .;

    /* Mutable Data & BSS (RW=1, NX=1) */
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

    /DISCARD/ :
    {
        *(.comment)
        *(.note.GNU-stack)
        *(.note.gnu.*)
        *(.eh_frame*)
    }
}
