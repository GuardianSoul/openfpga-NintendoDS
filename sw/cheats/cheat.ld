/* nds_cheat.bin: cheat.h */
SECTIONS
{
    .seven 0x00018000 : { *entry7.o(.text*) *run7.o(.text* .rodata* .data*) }
    .nine 0x06840800 : { *read9.o(.text* .rodata* .data*) }
    .head 0x06843FC0 : { *entry9.o(.text*) }
    ASSERT(SIZEOF(.seven) <= 0x800, "the ARM7's half is over 2 KiB")
    ASSERT(SIZEOF(.nine) <= 0x3000, "the reader is over 12 KiB")
    ASSERT(SIZEOF(.head) <= 0x38, "the header is over its 56 bytes")
    /DISCARD/ : { *(.ARM.attributes) *(.comment) *(.ARM.exidx*) *(.bss*) }
}
