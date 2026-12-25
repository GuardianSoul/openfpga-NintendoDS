@ One ARM9 memory kernel per image (ROW), N iterations: tools/rows.py subtracts two images' run times. The kernels and the
@ MPU regions are sw/tests/unitmem's (the DS's values: hwref runs 4, 22, 35, 40). Code runs from cached main RAM.
.syntax unified
.arm
.equ EXIT, 0x0F000000
.equ UNC,  0x02012000                       @ region 5: 8 KiB, C0B0
.equ MAIN, 0x02020000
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
    ldr     r1, =BASE
  .if ROW == 1 || ROW == 4                  @ (a store does not allocate: the lines first)
    add     r2, r1, #512
1:  ldr     r0, [r1], #32
    cmp     r1, r2
    bne     1b
    ldr     r1, =BASE
  .endif
    mov     r0, #0
    mov     r7, #0
    bl      kern1                           @ once for the I-cache and D-cache
    ldr     r1, =BASE
    ldr     r7, =(N - 1)
    bl      kern1
    mov     r0, #0
    ldr     r1, =EXIT
    str     r0, [r1]
9:  b       9b
    .ltorg
    .balign 32
.macro SEQ op, n, st
  .set i, 0
  .rept \n
    \op     r0, [r1, #i]
   .set i, i + \st
  .endr
.endm
kern1:
2:
  .if ROW == 0                              @ LDR, words in sequence
    SEQ     ldr, 64, 4
  .elseif ROW == 1
    SEQ     str, 64, 4
  .elseif ROW == 2
    SEQ     strh, 64, 4
  .elseif ROW == 3                          @ LDM8
    mov     r12, r1
   .rept 16
    ldmia   r12!, {r0, r3-r6, r8-r10}
   .endr
  .elseif ROW == 4                          @ STM8
    mov     r12, r1
   .rept 16
    stmia   r12!, {r0, r3-r6, r8-r10}
   .endr
  .elseif ROW == 5                          @ a new line each
    SEQ     ldr, 64, 32
    add     r1, r1, #2048
  .elseif ROW == 6
    SEQ     str, 64, 32
    add     r1, r1, #2048
  .elseif ROW == 7                          @ store, then load of the same word, 64 lines (memtime)
   .set i, 0
   .rept 64
    str     r0, [r1, #i]
    ldr     r3, [r1, #i]
    .set i, i + 32
   .endr
  .elseif ROW == 8                          @ NOPs, a 4 KiB sled
   .rept 1024
    mov     r0, r0
   .endr
  .elseif ROW == 9                          @ the same, I-cache cold
    mov     r3, #0
    mcr     p15, 0, r3, c7, c5, 0
   .rept 1024
    mov     r0, r0
   .endr
  .elseif ROW == 10                         @ LDM4
    mov     r12, r1
   .rept 16
    ldmia   r12!, {r0, r3-r5}
   .endr
  .elseif ROW == 11                         @ LDM2
    mov     r12, r1
   .rept 16
    ldmia   r12!, {r0, r3}
   .endr
  .elseif ROW == 12                         @ a store and four NOPs
   .set i, 0
   .rept 32
    str     r0, [r1, #i]
    nop
    nop
    nop
    nop
    .set i, i + 4
   .endr
  .elseif ROW == 13                         @ LDM8 starting at word 2 of a line
    add     r12, r1, #8
   .rept 16
    ldmia   r12!, {r0, r3-r6, r8-r10}
   .endr
  .endif
    subs    r7, r7, #1
    bge     2b
    bx      lr
