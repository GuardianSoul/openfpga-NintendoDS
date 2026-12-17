@ ARM7 timing probe for ds-rules R100-R102 (arm7-timing-20261201): a dependent ADD chain against independent ADDs,
@ and a conditional store right after a flag-setting ADDS against after a plain ADD. Each block runs twice; the
@ markers are `mov r12, #N` (retire trace +dbg). Exit code 0.
.syntax unified
.arm
.equ EXIT, 0x0F000000
.global _start
_start:
    mov     r5, #0x1000
    mov     r4, #0
    mov     r1, #2
1:  mov     r12, #1
    .rept 32
    add     r0, r0, #1
    .endr
    mov     r12, #2
    subs    r1, r1, #1
    bne     1b
    mov     r1, #2
2:  mov     r12, #3
    .rept 32
    add     r0, r2, #1
    .endr
    mov     r12, #4
    subs    r1, r1, #1
    bne     2b
    mov     r1, #2
3:  mov     r12, #5
    .rept 16
    adds    r3, r3, #1
    strne   r4, [r5]
    .endr
    mov     r12, #6
    subs    r1, r1, #1
    bne     3b
    mov     r1, #2
4:  mov     r12, #7
    .rept 16
    add     r3, r3, #1
    strne   r4, [r5]
    .endr
    mov     r12, #8
    subs    r1, r1, #1
    bne     4b
    mov     r11, #0
    ldr     r3, =EXIT
    str     r11, [r3]
    b       .
.ltorg
