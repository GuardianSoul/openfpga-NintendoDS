@ ARM9: byte loads from the GBA slot's save area (0x0A000000-0x0BFFFFFF), an 8-bit chip: the bus must see the byte's own
@ address. The testbench (+gsave=1) answers a read there with the byte of exactly the address on the bus, on all four lanes:
@ (a & 0xFF) ^ (a >> 8 & 0xFF) ^ 0xA5; any other read whose address is not a word's is an error there. Byte loads from
@ main RAM (uncached and cached) and the GBA ROM, which answer whole words, check that rule and their data.
@ First with the caches and the MPU off, then on. Exit code 0 = pass, else 0x100 save, 0x200 LDRSB, 0x300 main RAM,
@ 0x400 ROM, 0x500 word / + the offset (+ 0x1000 with the caches on).
.syntax unified
.arm
.include "cp15.inc"
.equ EXIT,  0x0F000000
.global _start
_start:
    msr     cpsr_c, #0xD3
    mov     r11, #0
again:
@ 256 bytes from three bases in the save area, each by its own load; r4 = the address
    adr     r10, bases
1:  ldr     r4, [r10], #4
    cmp     r4, #0
    beq     3f
    mov     r5, #0
2:  add     r6, r4, r5
    and     r7, r6, #0xFF
    eor     r7, r7, r6, lsr #8
    and     r7, r7, #0xFF
    eor     r7, r7, #0xA5
    ldrb    r8, [r4, r5]
    cmp     r8, r7
    movne   r0, #0x100
    bne     fail
    ldrsb   r8, [r4, r5]
    mov     r7, r7, lsl #24
    cmp     r8, r7, asr #24
    movne   r0, #0x200
    bne     fail
    add     r5, r5, #1
    cmp     r5, #256
    bne     2b
    b       1b
@ four byte loads back to back, offsets 0-3 (each its own access: no answer kept from the one before)
3:  mov     r5, #0
    ldr     r4, =0x0A000000
    ldrb    r0, [r4]
    ldrb    r1, [r4, #1]
    ldrb    r2, [r4, #2]
    ldrb    r3, [r4, #3]
    orr     r0, r0, r1, lsl #8
    orr     r0, r0, r2, lsl #16
    orr     r0, r0, r3, lsl #24
    ldr     r1, =0xA6A7A4A5
    cmp     r0, r1
    movne   r0, #0x100
    bne     fail
@ main RAM's uncached mirror, main RAM, the GBA ROM area: a word written, its bytes and itself read
    ldr     r9, =0x84C3A261
    mov     r12, #0x300
    ldr     r4, =0x02410040
    bl      bytes
    ldr     r4, =0x02011080
    bl      bytes
    mov     r12, #0x400
    ldr     r4, =0x08000100
    bl      bytes
    cmp     r11, #0
    movne   r0, #0
    bne     exit
@ again with the MPU, caches and TCMs on (the GBA area not cacheable, as games have it)
    CP15_REGIONS
    mov     r0, #0x0A
    mcr     p15, 0, r0, c2, c0, 0
    CP15_ENABLE
    mov     r11, #0x1000
    b       again

bytes:
    str     r9, [r4]
    mov     r5, #0
4:  ldrb    r8, [r4, r5]
    mov     r7, r5, lsl #3
    mov     r7, r9, lsr r7
    and     r7, r7, #0xFF
    cmp     r8, r7
    movne   r0, r12
    bne     fail
    add     r5, r5, #1
    cmp     r5, #4
    bne     4b
    ldr     r8, [r4]
    cmp     r8, r9
    movne   r0, #0x500
    bne     fail
    bx      lr
fail:
    and     r5, r5, #0xFF
    add     r0, r0, r5
    add     r0, r0, r11
exit:
    ldr     r1, =EXIT
    str     r0, [r1]
5:  b       5b
bases:
    .word   0x0A000000, 0x0A00FF40, 0x0BFF8000, 0
    .ltorg
