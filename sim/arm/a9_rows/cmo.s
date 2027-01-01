@ dsunits cmo.c's cache operations (R431): N bodies of OP over lines in the state ST, code from the I-cache. cmo.py subtracts two lengths.
@ OP: 0 NOP, 1 clean + invalidate, 2 clean, 3 invalidate, 4 clean + invalidate by set/way, 5 invalidate a code line, 6 as 1 on one line,
@ 7 drain, 8 the usual flush loop, 9 1 and a drain, 10 LDR. ST: 0 absent, 1 clean, 2 / 3 / 5 dirty in the lower / both / the upper half, 4 code lines present
@ CHK 1: main RAM is compared with what was stored, after the operations (1, 2, 4, 6, 8, 9) and a full invalidate
.syntax unified
.arm
.equ EXIT, 0x0F000000
.equ UNC,  0x02012000
.equ BUF,  0x02020000
.equ CODE, 0x02030000
.global _start
.macro CR n, v
    ldr     r0, =\v
    mcr     p15, 0, r0, c6, c\n, 0
.endm
_start:
    msr     cpsr_c, #0xD3
    CR      0, 0x04000033                   @ I/O, VRAM, palette, OAM: uncached
    CR      1, 0x0200002B                   @ main RAM: cached, write buffer
    CR      2, 0x0B00001B                   @ DTCM
    CR      3, 0xFFFF001D
    CR      4, 0x00000031                   @ ITCM
    CR      5, 0x02012019                   @ C0B0
    mov     r0, #0
    mcr     p15, 0, r0, c6, c6, 0
    CR      7, 0x0F00001B                   @ the bench's exit register
    mov     r0, #0x02
    mcr     p15, 0, r0, c2, c0, 0
    mov     r0, #0x0A
    mcr     p15, 0, r0, c2, c0, 1
    mov     r0, #0x02
    mcr     p15, 0, r0, c3, c0, 0
    ldr     r0, =0x33333333
    mcr     p15, 0, r0, c5, c0, 2
    mcr     p15, 0, r0, c5, c0, 3
    ldr     r0, =0x0B00000A
    mcr     p15, 0, r0, c9, c1, 0
    ldr     r0, =0x00000020
    mcr     p15, 0, r0, c9, c1, 1
    mov     r0, #0
    mcr     p15, 0, r0, c7, c5, 0
    mcr     p15, 0, r0, c7, c6, 0
    ldr     r0, =0x0005507D                 @ MPU, both caches and TCMs, round robin
    mcr     p15, 0, r0, c1, c0, 0

    ldr     r1, =BUF
    ldr     r0, =CODE
    ldr     r2, =0xE12FFF1E
    mov     r3, #512
1:  str     r2, [r0], #4                    @ 64 lines of BX LR
    subs    r3, r3, #1
    bne     1b
    ldr     r0, =CODE
    mov     r3, #64
1:  mcr     p15, 0, r0, c7, c10, 1
    add     r0, r0, #32
    subs    r3, r3, #1
    bne     1b
    add     r0, r1, #0x4000                 @ once over other lines, for the I-cache
    bl      kern
    mov     r3, #0                          @ the D-cache out, by set and way
1:  mov     r2, #0
2:  orr     r0, r2, r3, lsl #30
    mcr     p15, 0, r0, c7, c14, 2
    add     r2, r2, #32
    cmp     r2, #1024
    bne     2b
    add     r3, r3, #1
    cmp     r3, #4
    bne     1b
    mcr     p15, 0, r3, c7, c10, 4
  .if ST == 1 || ST == 2 || ST == 3 || ST == 5
    mov     r0, r1
    mov     r3, #LINES
1:  ldr     r2, [r0]
   .if ST == 2 || ST == 3
    str     r0, [r0, #4]
   .endif
   .if ST == 3 || ST == 5
    str     r0, [r0, #24]
   .endif
    add     r0, r0, #32
    subs    r3, r3, #1
    bne     1b
  .endif
  .if ST == 4
    ldr     r5, =CODE
    mov     r6, #64
1:  blx     r5
    add     r5, r5, #32
    subs    r6, r6, #1
    bne     1b
    add     r0, r1, #0x4000                 @ (the code lines took some of the kernel's)
    bl      kern
  .endif
  .if OP == 4
    mov     r0, #0
  .elseif OP == 5
    ldr     r0, =CODE
  .else
    mov     r0, r1
  .endif
    bl      kern
    mov     r0, #0
  .if CHK
    mcr     p15, 0, r0, c7, c10, 4
    mcr     p15, 0, r0, c7, c6, 0
    ldr     r1, =BUF
    mov     r3, #N
    mov     r6, #0
1:
   .if ST == 2 || ST == 3
    ldr     r2, [r1, #4]
    cmp     r2, r1
    addne   r6, r6, #1
   .endif
   .if ST == 3 || ST == 5
    ldr     r2, [r1, #24]
    cmp     r2, r1
    addne   r6, r6, #1
   .endif
    add     r1, r1, #32
    subs    r3, r3, #1
    bne     1b
    mov     r0, r6
  .endif
    ldr     r1, =EXIT
    str     r0, [r1]
9:  b       9b
    .ltorg
    .balign 32
kern:
  .if OP == 8
    add     r2, r0, #(N * 32)
1:  mcr     p15, 0, r0, c7, c14, 1
    add     r0, r0, #32
    cmp     r0, r2
    blt     1b
  .else
   .rept N
   .if OP == 0
    mov     r2, r2
   .elseif OP == 1 || OP == 6 || OP == 9
    mcr     p15, 0, r0, c7, c14, 1
   .elseif OP == 2
    mcr     p15, 0, r0, c7, c10, 1
   .elseif OP == 3
    mcr     p15, 0, r0, c7, c6, 1
   .elseif OP == 4
    mcr     p15, 0, r0, c7, c14, 2
   .elseif OP == 5
    mcr     p15, 0, r0, c7, c5, 1
   .elseif OP == 10
    ldr     r2, [r0]
   .endif
   .if OP == 7 || OP == 9
    mcr     p15, 0, r0, c7, c10, 4
   .endif
   .if OP != 6 && OP != 7
    add     r0, r0, #32
   .endif
   .endr
  .endif
    bx      lr
