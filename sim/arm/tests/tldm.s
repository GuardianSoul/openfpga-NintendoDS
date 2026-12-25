@ ARM9: LDMIA Rb!, {list} for every low base and every list, in Thumb and in ARM state, where the two differ when the base is
@ in the list: Thumb never writes the base back (the loaded word stays), ARM (ARMv5) writes it back when the base is the only
@ register or not the last. After each block a MOV r8, Rb right behind it, so the base's bypass is checked too. Three
@ places: cached main RAM, uncached main RAM, the DTCM.
@ Exit code 0 = pass, else place << 16 (1, 2, 3) | ARM state << 11 | base << 8 | list; the wrong register is in r3 then.
.syntax unified
.arm
.include "cp15.inc"
.equ EXIT, 0x0F000000
.global _start
_start:
    msr     cpsr_c, #0xD3
    CP15_REGIONS
    CP15_ENABLE
    mov     r9, #0x10000                    @ the case
place:
    mov     r0, r9, lsr #16
    adr     r1, places
    ldr     r10, [r1, r0, lsl #2]           @ the words: 0xA0 + k at r10 + 4 k
    mov     r1, #0
1:  add     r2, r1, #0xA0
    str     r2, [r10, r1, lsl #2]
    add     r1, r1, #1
    cmp     r1, #9
    bne     1b
case:
    tst     r9, #0xFF                       @ (no empty list)
    addeq   r9, r9, #1
    mov     r11, r9, lsr #8
    and     r11, r11, #7                    @ the base
    @ r0-r7 = 0x50 + n, the base = r10
    ldr     r0, =regs
    mov     r1, #0
1:  add     r2, r1, #0x50
    cmp     r1, r11
    moveq   r2, r10
    str     r2, [r0, r1, lsl #2]
    add     r1, r1, #1
    cmp     r1, #8
    bne     1b
    mov     r2, r9, lsl #21
    mov     r2, r2, lsr #21                 @ base << 8 | list
    tst     r9, #0x800
    ldreq   r12, =ttab + 1                  @ Thumb: 6 bytes a case and 2 over
    ldrne   r12, =atab                      @ ARM: 12 bytes, and 4 over
    addeq   r12, r12, r2, lsl #3
    addne   r12, r12, r2, lsl #4
    ldmia   r0, {r0-r7}
    blx     r12
    ldr     r12, =regs + 32
    stmia   r12, {r0-r8}
    @ the check: r4 = the word's number so far
    ldr     r5, =regs + 32
    mov     r3, #0
    mov     r4, #0
2:  mov     r6, #1
    tst     r9, r6, lsl r3
    addne   r1, r4, #0xA0                   @ in the list: the next word
    addne   r4, r4, #1
    addeq   r1, r3, #0x50
    cmp     r3, r11
    bne     4f
    @ the base: written back if it isn't in the list; in the list, in ARM state, if it is alone or not the last
    and     r7, r9, #0xFF
    tst     r9, r6, lsl r3
    beq     3f
    tst     r9, #0x800
    beq     4f                              @ Thumb: the loaded word
    cmp     r7, r6, lsl r3
    beq     3f
    mov     r2, r7, lsr r3
    cmp     r2, #1
    beq     4f                              @ the last: the loaded word
3:  mov     r1, r10                         @ r10 + 4 * the count
    mov     r2, r7
5:  tst     r2, #1
    addne   r1, r1, #4
    movs    r2, r2, lsr #1
    bne     5b
4:  ldr     r2, [r5, r3, lsl #2]
    cmp     r2, r1
    bne     fail
    cmp     r3, r11                         @ and the MOV right behind the block
    ldreq   r2, [r5, #32]
    cmpeq   r2, r1
    bne     6f
7:  add     r3, r3, #1
    cmp     r3, #8
    bne     2b
    add     r9, r9, #1
    tst     r9, #0x1000
    beq     case
    add     r9, r9, #0xF000                 @ the next place
    cmp     r9, #0x40000
    blo     place
    mov     r0, #0
    b       out
6:  cmp     r3, r11
    bne     7b                              @ (another register: nothing to compare)
fail:
    mov     r0, r9
out:
    ldr     r1, =EXIT
    str     r0, [r1]
1:  b       1b
places:
    .word   0, 0x02010000, 0x02414000, 0x0B001000
    .ltorg
.bss
.align 5
regs:   .space 128
.text
.align 4
atab:
    .set    c, 0
  .rept 2048
    .word   0xE8B00000 | (c >> 8) << 16 | (c & 0xFF)    @ ldmia rb!, {list}
    .word   0xE1A08000 | (c >> 8)                       @ mov r8, rb
    .word   0xE12FFF1E, 0                               @ bx lr
    .set    c, c + 1
  .endr
.thumb
.align 4
ttab:
    .set    c, 0
  .rept 2048
    .hword  0xC800 | c                                  @ ldmia rb!, {list}
    .hword  0x4680 | (c >> 8) << 3                      @ mov r8, rb
    .hword  0x4770, 0                                   @ bx lr
    .set    c, c + 1
  .endr
