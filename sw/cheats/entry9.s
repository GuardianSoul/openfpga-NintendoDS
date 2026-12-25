@ boot9.s calls the word after the header's first (VRAM bank C, page 7, nds_ss's mode: the SRAM at 0x03800000). Every register
@ stays; the stack is in the SRAM. Its last words are the last lines the VRAM port holds of page 7: boot9.s reads two others
        .syntax unified
        .arm
        .section .text.head, "ax"
        .global head
head:   .word   0x43683752              @ boot9.s CHEATS
        str     sp, [pc, #44]           @ (0x38 of these 64 bytes)
        ldr     sp, =0x0382BFF0
        push    {r0-r12, lr}
        bl      read9
        pop     {r0-r12, lr}
        ldr     sp, [pc, #24]
        bx      lr
        .ltorg
