@ Directed timing test: the write buffer's depth (R97/R98: ten entries, the 11th store waits, no merging). An STM of
@ N words into write-through memory that misses the D-cache puts N entries in the buffer; with N above the depth the
@ STM waits for the bus. Built for N = 8..11 (--defsym N=..); read the STM's retire cycle against the next one's from
@ the testbench's +op0 log (wbdepth.py). Exit code 0.
.syntax unified
.arm
.include "cp15.inc"
.equ EXIT, 0x0F000000
.equ WT, 0x02020000                         @ region 3: D cached, write-through (a miss goes to the write buffer)
.global _start
_start:
    msr     cpsr_c, #0xD3
    ldr     sp, =0x020FC000
    CP15_REGIONS
    CP15_ENABLE
    ldr     r4, =WT
    mov     r0, #1
    mov     r1, #2
    mov     r2, #3
    mov     r3, #4
    mov     r5, #6
    mov     r6, #7
    mov     r7, #8
    mov     r8, #9
    mov     r9, #10
    mov     r10, #11
    mov     r12, #12
    mcr     p15, 0, r0, c7, c10, 4          @ drain: the buffer starts empty
    nop
    nop
    nop
    nop
.if N == 8
    stmia   r4, {r0-r3, r5-r7, r12}
.elseif N == 9
    stmia   r4, {r0-r3, r5-r8, r12}
.elseif N == 10
    stmia   r4, {r0-r3, r5-r9, r12}
.else
    stmia   r4, {r0-r3, r5-r10, r12}
.endif
    mov     r11, #0                         @ the marker: its retire cycle against the STM's
    add     r11, r11, #0
    mcr     p15, 0, r0, c7, c10, 4
    @ every word reached memory, in order: read back through the uncached mirror (0x02400000 + the address)
    ldr     r4, =WT + 0x00400000
    adr     r5, expect
    mov     r6, #0
1:  ldr     r1, [r4, r6, lsl #2]
    ldr     r2, [r5, r6, lsl #2]
    cmp     r6, #N - 1
    moveq   r2, #12                         @ the last word is r12's
    cmp     r1, r2
    addne   r11, r6, #0x100                 @ fail: 0x100 + the word
    bne     2f
    add     r6, r6, #1
    cmp     r6, #N
    bne     1b
2:  ldr     r0, =EXIT
    str     r11, [r0]
    b       .
expect:
    .word   1, 2, 3, 4, 6, 7, 8, 9, 10, 11, 12
.ltorg
