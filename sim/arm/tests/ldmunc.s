@ ARM9: LDM from uncached main RAM (the 0x02400000 alias), for arm9_mem RDP's line burst: every start word in a line,
@ 1 to 12 registers, all four modes, with write-back, to pc; then a store into the line's rest right behind an LDM and
@ a load of it (the burst's later words must not answer), a load of the next word, a cached LDM behind an uncached one,
@ and a register that changes at every read (each load must read it once).
@ Exit code 0 = pass, else the check's number (0x100 IA, 0x200 IB, 0x300 DA, 0x400 DB, 0x500 pc, 0x600 store, 0x700 next,
@ 0x800 cached, 0x900 device) + the register count.
.syntax unified
.arm
.include "cp15.inc"
.equ EXIT,  0x0F000000
.ifndef ALIAS
.equ ALIAS, 0x02410000                  @ (-defsym ALIAS=0x06820000 and the like: VRAM, palette, OAM, arm9_mem RDP bit 2)
.endif
.equ CACHED, 0x02011000
.global _start
_start:
    msr     cpsr_c, #0xD3
    CP15_REGIONS
    CP15_ENABLE
    ldr     r0, =ALIAS
    mov     r2, #0
1:  add     r3, r2, #0x5A00
    str     r3, [r0, r2, lsl #2]            @ word k = 0x5A00 + k
    add     r2, r2, #1
    cmp     r2, #64
    bne     1b
    ldr     r0, =CACHED
    mov     r2, #0
1:  add     r3, r2, #0x7700
    str     r3, [r0, r2, lsl #2]
    add     r2, r2, #1
    cmp     r2, #16
    bne     1b

@ r14 = the word the LDM starts at (8..15 in the buffer), r13 = the base
@ CHK code, last, first: r1.. = 0x5A00 + first ..
.macro CHKR code, n
    ldr     r0, =0x5A00
    add     r0, r0, r14
  .irp r, 1,2,3,4,5,6,7,8,9,10,11,12
   .if \r <= \n
    cmp     r\r, r0
    ldrne   r0, =(\code + \n)
    bne     fail
    add     r0, r0, #1
   .endif
  .endr
.endm

.macro LDMS n
    mov     r14, #8
1:  ldr     r13, =ALIAS
    add     r13, r13, r14, lsl #2
    ldmia   r13, {r1-r\n}
    CHKR    0x100, \n
    ldmia   r13!, {r1-r\n}
    CHKR    0x110, \n
    sub     r13, r13, #(4*\n + 4)
    ldmib   r13!, {r1-r\n}
    CHKR    0x200, \n
    ldmda   r13, {r1-r\n}
    CHKR    0x300, \n
    add     r13, r13, #4
    ldmdb   r13!, {r1-r\n}
    CHKR    0x400, \n
    ldr     r0, =ALIAS
    add     r0, r0, r14, lsl #2
    cmp     r13, r0
    ldrne   r0, =0x4F0
    bne     fail
    add     r14, r14, #1
    cmp     r14, #16
    bne     1b
    .ltorg
.endm
    b       2f
    .ltorg
2:
  .irp n, 1,2,3,4,5,6,7,8,9,10,11,12
    LDMS    \n
    b       3f
    .ltorg
3:
  .endr

@ pc from an uncached and a cached stack, every start word, going up (IA) and down (DB): the values, the return, the base
.macro POPPC code
    adr     r3, 5f
    mov     r1, #0x11
    mov     r2, #0x22
    stmia   r13, {r1, r2, r3}
    mov     r1, #0
    mov     r2, #0
    ldmia   r13!, {r1, r2, pc}
    ldr     r0, =(\code + 1)
    b       fail
5:  cmp     r1, #0x11
    cmpeq   r2, #0x22
    ldrne   r0, =(\code + 2)
    bne     fail
    add     r0, r12, r14, lsl #2
    add     r0, r0, #12
    cmp     r13, r0
    ldrne   r0, =(\code + 3)               @ the base after a load into the pc
    bne     fail
    adr     r3, 6f
    str     r3, [r13, #-4]
    mov     r1, #0
    mov     r2, #0
    ldmdb   r13!, {r1, r2, pc}
    ldr     r0, =(\code + 4)
    b       fail
6:  cmp     r1, #0x11
    cmpeq   r2, #0x22
    ldrne   r0, =(\code + 5)
    bne     fail
    add     r0, r12, r14, lsl #2
    cmp     r13, r0
    ldrne   r0, =(\code + 6)
    bne     fail
.endm
    mov     r14, #0
4:  ldr     r12, =ALIAS + 0x200
    add     r13, r12, r14, lsl #2
    POPPC   0x500
    ldr     r12, =CACHED + 0x200
    add     r13, r12, r14, lsl #2
    POPPC   0x510
    add     r14, r14, #1
    cmp     r14, #8
    bne     4b
    b       2f
    .ltorg
2:

@ an LDM of n words from word a, then d nops, a store of a new value into word w of the line and a load of it
@ (a, n, d and w swept)
    ldr     r13, =0x1000
    mov     r12, #0                         @ a
6:  mov     r11, #0                         @ w
7:  mov     r10, #0                         @ d
8:  ldr     r9, =ALIAS + 0x300
    add     r8, r9, r12, lsl #2
    add     r13, r13, #1
    adr     r7, 9f
    add     r7, r7, r10, lsl #2
    ldmia   r8, {r1, r2}
    bx      r7
9:  nop
    nop
    nop
    nop
    nop
    nop
    nop
    nop
    str     r13, [r9, r11, lsl #2]
    ldr     r3, [r9, r11, lsl #2]
    cmp     r3, r13
    ldrne   r0, =0x601
    bne     fail
    ldmia   r8, {r1, r2}                    @ no gap: straight behind the LDM
    str     r10, [r9, r11, lsl #2]
    ldr     r3, [r9, r11, lsl #2]
    cmp     r3, r10
    ldrne   r0, =0x602
    bne     fail
    ldmia   r8, {r1, r2}
    ldr     r4, [r9, r11, lsl #2]           @ a load of any word of the line behind the LDM
    cmp     r4, r10
    ldrne   r0, =0x701
    bne     fail
    add     r10, r10, #1
    cmp     r10, #8
    bne     8b
    add     r11, r11, #1
    cmp     r11, #8
    bne     7b
    add     r12, r12, #1
    cmp     r12, #8
    bne     6b

@ a cached LDM and a hit right behind an uncached LDM
    ldr     r12, =CACHED
    ldr     r11, =ALIAS + 0x20
    ldmia   r12, {r1-r4}
    ldmia   r11, {r5-r6}
    ldmia   r12, {r1-r4}
    ldr     r7, [r12, #20]
    ldmia   r11, {r8-r10}
    ldr     r0, =0x7700
    cmp     r1, r0
    addeq   r0, r0, #3
    cmpeq   r4, r0
    addeq   r0, r0, #2
    cmpeq   r7, r0
    ldreq   r0, =0x5A08
    cmpeq   r5, r0
    cmpeq   r8, r0
    ldrne   r0, =0x801
    bne     fail
@ words read by an LDM, then changed: a second LDM reads them again
    mov     r1, #0x31
    mov     r2, #0x32
    mov     r3, #0x33
    ldr     r9, =ALIAS + 0x300
    ldmia   r9, {r4-r6}
    stmia   r9, {r1-r3}
    ldmia   r9, {r4-r6}
    cmp     r4, r1
    cmpeq   r5, r2
    cmpeq   r6, r3
    ldrne   r0, =0x802
    bne     fail

@ the testbench's DISPSTAT flips bit 0 at every read
    ldr     r9, =0x04000004
    mov     r10, #64
    ldr     r1, [r9]
10: ldr     r2, [r9]
    eor     r3, r1, r2
    tst     r3, #1
    ldreq   r0, =0x901
    beq     fail
    ldr     r1, [r9]
    ldr     r4, [r11]                       @ an uncached main RAM word between
    eor     r3, r1, r2
    tst     r3, #1
    ldreq   r0, =0x902
    beq     fail
    subs    r10, r10, #1
    bne     10b
    mov     r0, #0
fail:
    ldr     r1, =EXIT
    str     r0, [r1]
11: b       11b
