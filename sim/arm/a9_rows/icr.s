@ The regions' code cache bits (CP15 c2, opcode 1; arm9_mem ICR): 256 NOPs in main RAM, N times, in the case CASE. icr.py subtracts two images' times.
@ 0 as the SDK and calico (region 1: main RAM, its bit), 1 region 1's bit off, another region's on, 2 all eight off (what a state saved without ICR holds),
@ 3 region 2 covers main RAM as well, without the bit: the higher one counts, 4 region 1 without, region 2 with the bit, 5 region 2 without the bit covers 1 MB:
@ not looked at, 6 region 1 switched off: no region covers it all, 7 on, off and on again. The exit code is 0 if the register reads back what was written
.syntax unified
.arm
.equ EXIT, 0x0F000000
.equ UNC,  0x02012000
.global _start
.macro CR n, v
    ldr     r0, =\v
    mcr     p15, 0, r0, c6, c\n, 0
.endm
.macro IC v
    mov     r5, #\v
    mcr     p15, 0, r5, c2, c0, 1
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

    IC      0x42
  .if CASE == 1
    IC      0x40
  .elseif CASE == 2
    IC      0
  .elseif CASE == 3
    CR      2, 0x0200002B
    IC      0x42
  .elseif CASE == 4
    CR      2, 0x0200002B
    IC      0x44
  .elseif CASE == 5
    CR      2, 0x02000027
    IC      0x42
  .elseif CASE == 6
    CR      1, 0x0200002A
    CR      2, 0x02000029                   @ (2 MB, for the data)
    IC      0x40
  .elseif CASE == 7
    IC      0x40
    bl      kern
    IC      0x42
  .endif
    mov     r7, #N
1:  bl      kern
    subs    r7, r7, #1
    bne     1b
    mrc     p15, 0, r0, c2, c0, 1
    subs    r0, r0, r5
    ldr     r1, =EXIT
    str     r0, [r1]
9:  b       9b
    .ltorg
    .balign 32
kern:
    .rept 255
    nop
    .endr
    bx      lr
