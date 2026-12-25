@ The ARM7's cheat program, in SRAM at 0x00018000: sw/savestate/entry7.s comes here from the FIQ vector when the trap is the
@ cheats'. The FIQ has its own r8-r14; run7 uses r0-r12
        .syntax unified
        .arm
        .section .text.entry7, "ax"
        .global entry7
entry7:
        ldr     r8, =0x04000F1C
        ldr     r9, [r8]
        tst     r9, #0x40000            @ the DS fell asleep as the trap came: back to sleep, no codes
        bne     1f
        ldr     sp, =0x0001C000
        push    {r0-r7, lr}
        b       run7
        .global ran7
ran7:   pop     {r0-r7, lr}
        ldr     r8, =0x04000F1C
        mov     r9, #0x10
        strb    r9, [r8, #3]            @ taken
        ldr     r9, [r8]                @ (the write is through before the FIQ can be taken again)
        subs    pc, lr, #4
1:      mov     r9, #0x10
        strb    r9, [r8, #3]
        ldr     r9, [r8]
        mov     r10, #0x04000000
        mov     r9, #0xC0
        strb    r9, [r10, #0x301]       @ until an enabled interrupt or a trap
        nop
        nop
        ldr     r9, [r8]
        tst     r9, #0x280000
        movne   pc, #0xE000             @ a trap: sw/savestate/entry7.s, lr as the FIQ left it
        subs    pc, lr, #4
        .ltorg
