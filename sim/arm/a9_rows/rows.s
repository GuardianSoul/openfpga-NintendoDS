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
  .if ROW == 1 || ROW == 4 || ROW == 2                  @ (a store does not allocate: the lines first)
    add     r2, r1, #512
1:  ldr     r0, [r1], #32
    cmp     r1, r2
    bne     1b
    ldr     r1, =BASE
  .endif
  .if ROW >= 40 && ROW < 80
    str     r1, [r1]
  .endif
  .if ROW >= 70 && ROW < 80                 @ cacheorg's list: a line each, BX LR in every word (70, 71: a new line each time; 72, 73: one)
    add     r5, r1, #0x100
    ldr     r2, =MAIN
    ldr     r3, =0xE12FFF1E
    add     r4, r2, #4096
1:  str     r3, [r2], #4
    cmp     r2, r4
    bne     1b
    mcr     p15, 0, r0, c7, c10, 4
    sub     r2, r2, #4096
    mov     r4, #128
1:  str     r2, [r5], #4
  .if ROW < 72
    add     r2, r2, #32
  .endif
    subs    r4, r4, #1
    bne     1b
    mov     r6, #0
    mov     r9, #0
    mov     r10, #0xFF
    mov     r12, #0
  .endif
    mov     r0, #0
    mov     r7, #0
  .ifdef ITC                                @ the kernel runs in the ITCM (memtime's does)
    ldr     r2, =kern1
  .if ITC == 1
    mov     r3, #0x01000000
  .else                                     @ or from uncached main RAM
    ldr     r3, =UNC
  .endif
  .if ITC == 1
    mov     r11, r3
  .else
    add     r11, r3, #0x400000              @ (the core caches code anywhere in main RAM proper, not in its mirrors)
  .endif
    ldr     r4, =kend
3:  ldr     r5, [r2], #4
    str     r5, [r3], #4
    cmp     r2, r4
    blo     3b
  .else
    ldr     r11, =kern1
  .endif
  .if ROW >= 70 && ROW < 80
    add     r5, r1, #0xFC
  .endif
    blx     r11                             @ once for the I-cache and D-cache
    ldr     r1, =BASE
    ldr     r7, =(N - 1)
    blx     r11
  .if ROW != 93
    mov     r0, #0
  .endif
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
  .elseif ROW == 30                         @ a new line each, the same 64 again (uncached)
    SEQ     ldr, 64, 32
  .elseif ROW == 31                         @ LDRH, a new line each, the same 64 again (uncached)
   .rept 64
    ldrh    r0, [r1], #32                   @ (an LDRH's offset ends at 255)
   .endr
    sub     r1, r1, #2048
  .elseif ROW == 32                         @ STRH, halfword after halfword
    SEQ     strh, 64, 2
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
  .elseif ROW == 14                         @ LDRH
    SEQ     ldrh, 64, 4
  .elseif ROW == 15                         @ STM8 without the loads of ROW 4 before it
    mov     r12, r1
   .rept 16
    stmia   r12!, {r0, r3-r6, r8-r10}
   .endr
  .elseif ROW == 16                         @ STM2
    mov     r12, r1
   .rept 16
    stmia   r12!, {r0, r3}
   .endr
  .elseif ROW == 17                         @ a halfword store and four NOPs
   .set i, 0
   .rept 32
    strh    r0, [r1, #i]
    nop
    nop
    nop
    nop
    .set i, i + 4
   .endr
  .elseif ROW == 18                         @ LDM8, a new line each
    mov     r12, r1
   .rept 16
    ldmia   r12!, {r0, r3-r6, r8-r10}
   .endr
    add     r1, r1, #512
  .elseif ROW == 19                         @ STM8, a new line each
    mov     r12, r1
   .rept 16
    stmia   r12!, {r0, r3-r6, r8-r10}
   .endr
    add     r1, r1, #512
  .elseif ROW == 20                         @ STM2, a new line each two
    mov     r12, r1
   .rept 32
    stmia   r12!, {r0, r3}
   .endr
    add     r1, r1, #256
  .elseif ROW == 70 || ROW == 72 || ROW == 71 || ROW == 73   @ cacheorg's timed pass, D (70, 72) and I (71, 73), in the ITCM
    mov     r8, lr
   .rept 16
    cmp     r9, r9
    beq     9f
    nop
9:  cmp     r9, r10
    ldreq   r3, [r1]
    ldrheq  r3, [r3]
    streq   r3, [r1]
    cmp     r9, #((ROW & 1) ^ 1)
    ldr     r3, [r5, #4]!
    bne     8f
   .if ROW & 1
8:  add     r4, r4, #1
    blx     r3
    cmp     r9, r10
    beq     7f
7:
   .else
    nop
8:  add     r4, r4, #1
    cmp     r9, r10
    ldr     r3, [r3]
    beq     7f
7:
   .endif
   .endr
    mov     lr, r8
  .elseif ROW >= 80 && ROW < 84             @ lat2d's kernels: the same address each time (80 LDR, 81 LDRH, 82 LDM4, 83 LDM8)
   .rept 16
   .if ROW == 80
    ldr     r3, [r1]
   .elseif ROW == 81
    ldrh    r3, [r1]
   .elseif ROW == 82
    ldmia   r1, {r3-r6}
   .else
    ldmia   r1, {r3-r6, r8-r10, r12}
   .endif
   .endr
  .elseif ROW == 86                         @ busload's and dsunits snd's k_miss as compiled (Thumb): a new line each pass
    mov     r5, r4
    mov     r4, r1
    add     r12, pc, #1
    bx      r12
    .thumb
    .balign 32
    nop
    nop
    movs    r3, #0x80
    lsls    r3, r3, #4                      @ (64 lines; the probes: 2,048 and 1,024)
    adds    r1, r4, r3
    movs    r3, #0
8:  ldr     r2, [r4]
    adds    r4, #0x20
    adds    r3, r3, r2
    cmp     r1, r4
    bne     8b
    .balign 4
    bx      pc
    nop
    .arm
    mov     r4, r5
  .elseif ROW >= 87 && ROW <= 92            @ dsunits gxstr: the same port each time, with 0, 1, 2, 4, 8, 16 NOPs behind each store
   .set nn, (1 << (ROW - 87)) >> 1
   .rept 32
    str     r0, [r1]
    .rept nn
    mov     r0, r0
    .endr
   .endr
  .elseif ROW == 94                         @ STMs of four words to the same port, back to back
   .rept 32
    stmia   r1, {r2-r5}
   .endr
  .elseif ROW == 93                         @ dsunits math: the first k NOPs after the start with which the unit is ready in all eight tries (r0
    .equ    MCNT, BASE & 0xF0               @ bits 7:0), in any (15:8), and how often it is busy at a larger k (23:16). BASE: DIVCNT or SQRTCNT
    mov     r2, r1
    ldr     r3, =MODE
    strh    r3, [r2]
   .if MCNT == 0x80
    ldr     r3, =NLO
    str     r3, [r2, #0x10]
    ldr     r3, =NHI
    str     r3, [r2, #0x14]
    ldr     r3, =DHI
    str     r3, [r2, #0x1C]
    ldr     r0, =DLO
    str     r0, [r2, #0x18]!
    sub     r5, r2, #0x18
   .else
    ldr     r3, =NHI
    str     r3, [r2, #0x0C]
    ldr     r0, =NLO
    str     r0, [r2, #0x08]!
    sub     r5, r2, #0x08
   .endif
    mov     r8, #0xFF
    mov     r9, #0xFF
    mov     r10, #0
    mov     r4, #0
4:  mov     r6, #0
    mov     r3, #0
5:  ldrh    r12, [r5]
    tst     r12, #0x8000
    bne     5b
    rsb     r12, r3, #7                     @ either phase of the bus clock
    add     pc, pc, r12, lsl #2
    mov     r0, r0
   .rept 7
    mov     r0, r0
   .endr
    rsb     r12, r4, #80
    str     r0, [r2]
    add     pc, pc, r12, lsl #2
    mov     r0, r0
   .rept 80
    mov     r0, r0
   .endr
    ldrh    r12, [r5]
    tst     r12, #0x8000
    addne   r6, r6, #1
    add     r3, r3, #1
    cmp     r3, #8
    bne     5b
    cmp     r6, #8
    beq     6f
    cmp     r9, #0xFF
    moveq   r9, r4
6:  cmp     r6, #0
    bne     6f
    cmp     r8, #0xFF
    moveq   r8, r4
    b       7f
6:  cmp     r8, #0xFF
    addne   r10, r10, #1
7:  add     r4, r4, #1
    cmp     r4, #80
    bne     4b
    orr     r0, r8, r9, lsl #8
    orr     r0, r0, r10, lsl #16
  .elseif ROW == 84 || ROW == 85            @ lat2d's loops as compiled into the probe (Thumb): 256 LDRH (84), 256 LDRH and STRH (85)
    mov     r6, r7
    mov     r7, r1
    mov     r5, r1
    add     r12, pc, #1
    bx      r12
    .thumb
    .balign 32
    movs    r0, #0x80
    lsls    r0, r0, #1
   .if ROW == 84
    movs    r3, #0
8:  movs    r2, #0xf
    ands    r2, r3
    lsls    r2, r2, #1
    adds    r3, #1
    ldrh    r2, [r7, r2]
    cmp     r3, r0
    bne     8b
   .else
    movs    r2, #0
8:  movs    r3, #0xf
    ands    r3, r2
    lsls    r3, r3, #1
    ldrh    r1, [r7, r3]
    adds    r2, #1
    strh    r1, [r7, r3]
    cmp     r2, r0
    bne     8b
   .endif
    .balign 4
    bx      pc
    nop
    .arm
    mov     r1, r5
    mov     r7, r6
  .elseif ROW >= 40                         @ the pieces of cacheorg's loop (hwref run 36): 16 of each, data in the DTCM at BASE
    movs    r3, #1                          @ (Z clear)
    mov     r5, r1
   .rept 16
   .if ROW == 40
    ldreq   r3, [r1]
   .elseif ROW == 41
    ldrheq  r3, [r1]
   .elseif ROW == 42
    streq   r3, [r1]
   .elseif ROW == 43
    addeq   r3, r3, #1
   .elseif ROW == 44                        @ a load with writeback, a taken branch
    ldr     r3, [r5, #4]!
    bne     9f
    nop
9:
   .elseif ROW == 45                        @ a branch, a compare, a branch
    cmp     r1, #0
    bne     9f
    nop
9:
   .elseif ROW == 46                        @ the pointer's load, two others, the load through it, a branch not taken
    ldr     r3, [r5]
    add     r4, r4, #0
    cmp     r1, #0
    ldr     r3, [r3]
    beq     9f
9:
   .elseif ROW == 47                        @ the loop's timed pass as it is (17 clocks by the TRM; the DS 8.65 system cycles)
    cmp     r1, r1
    beq     9f
    nop
9:  cmp     r1, #0
    ldreq   r3, [r1]
    ldrheq  r3, [r3]
    streq   r3, [r1]
    cmp     r1, #1
    ldr     r3, [r5]
    bne     8f
    nop
8:  add     r4, r4, #1
    cmp     r1, r4
    ldr     r3, [r3]
    beq     7f
7:
   .elseif ROW == 50
    ldreq   r3, [r1]
    add     r4, r3, #1
   .elseif ROW == 51
    ldrheq  r3, [r1]
    add     r4, r3, #1
   .elseif ROW == 52
    ldmiaeq r1, {r3-r6, r8-r10, r12}
   .elseif ROW == 53
    stmiaeq r1, {r3-r6, r8-r10, r12}
   .elseif ROW == 54
    ldmiaeq r1, {r3-r6, r8-r10, pc}
   .elseif ROW == 55
    ldreq   pc, [r1]
   .elseif ROW == 56
    muleq   r3, r4, r3
   .elseif ROW == 57
    muleq   r3, r4, r3
    add     r4, r3, #1
   .elseif ROW == 58
    smulleq r3, r4, r5, r6
   .elseif ROW == 59
    swpeq   r3, r4, [r1]
   .elseif ROW == 60
    bxeq    lr
   .elseif ROW == 61
    ldrdeq  r4, r5, [r1]
   .elseif ROW == 62
    msreq   cpsr_f, r3
   .elseif ROW == 63
    movseq  r3, r4, lsl r5
   .elseif ROW == 64
    cmp     r1, #0
    ldreq   r3, [r1]
    add     r4, r3, #1
   .elseif ROW == 65
    ldmiaeq r1!, {r3, r4}
   .elseif ROW == 66
    mcreq   p15, 0, r3, c7, c10, 4
   .elseif ROW == 67
    streq   r3, [r1]
    ldr     r4, [r1]
   .elseif ROW == 68
    blxeq   r3
   .elseif ROW == 48                        @ writeback loads alone
    ldr     r3, [r5, #4]!
   .elseif ROW == 49                        @ the branches of the loop without the skipped loads
    cmp     r1, r1
    beq     9f
    nop
9:  cmp     r1, #0
    cmp     r1, #1
    ldr     r3, [r5]
    bne     8f
    nop
8:  add     r4, r4, #1
    cmp     r1, r4
    ldr     r3, [r3]
    beq     7f
7:
   .endif
   .endr
  .endif
    subs    r7, r7, #1
    bge     2b
    bx      lr
    .ltorg
kend:
