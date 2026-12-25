@ The I-cache's invalidate-all writes the address of the fetch then waiting as every way's (invalid) tag. Run it from ITCM at
@ 0x01FF4000 (tag bits 23:12 0xFF4) and call code at 0x0200Bxxx (0x00B, the complement) next: the RAM model's inverted answer
@ to a fetch lookup that collides with the fill's tag write then shows two valid ways with that tag. The core must refuse it.
.syntax unified
.arm
.include "cp15.inc"
.global _start
.section .text
_start:
    msr     cpsr_c, #0xD3
    CP15_REGIONS
    mov     r0, #0x20                       @ ITCM 32 MB, as games have it (32 KB mirrored)
    mcr     p15, 0, r0, c9, c1, 1
    CP15_ENABLE
    ldr     r0, =inval
    ldr     r1, =0x01FF4000
    mov     r2, #16
1:  ldr     r3, [r0], #4
    str     r3, [r1], #4
    subs    r2, r2, #1
    bne     1b
    mov     r11, #0
    ldr     r4, =0x0200B000
    mov     r5, #32
2:  mov     r0, #0
    ldr     r12, =0x01FF4000
    mov     lr, pc
    bx      r12
    add     r11, r0, r11, ror #3
    add     r4, r4, #0x60
    subs    r5, r5, #1
    bne     2b
    ldr     r0, =0xC3A5E0F1
    ldr     r1, =0x0F000000
    str     r11, [r1]
3:  b       3b
inval:
    mcr     p15, 0, r0, c7, c5, 0
    .rept 10
    add     r0, r0, #1
    .endr
    bx      r4
    .rept 4
    nop
    .endr
    .ltorg
    .org    0xB000
    .rept 32
    add     r0, r0, r4
    eor     r0, r0, r0, ror #7
    add     r0, r0, #0x11
    eor     r0, r0, r0, ror #5
    add     r0, r0, #0x23
    eor     r0, r0, r0, ror #3
    add     r0, r0, #0x35
    bx      lr
    .space  0x40
    .endr
