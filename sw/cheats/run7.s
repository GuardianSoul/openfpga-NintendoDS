@ The ARM7's half: the Action Replay DS codes of one game, once a frame. Written from GBATEK's description ("DS Cart Cheat
@ Action Replay DS", the rules of version 1.54); no other program's code. In assembly, as each word of the program and of the
@ list is a slow read of the SRAM: a code is 8 to 15 instructions (a compiler's took 20 to 55, and lists loop over hundreds)
@ r0 a code's first word, r1 its second, r2 r3 free; r4 the loop's rounds left, r5 its first code (0: none), r6 its conditions;
@ r7 struct list (cheat.h), r8 the next code, r9 the end; r10 offset, r11 data;
@ lr free (one caller: entry7.s, back to its label ran7);
@ r12 the conditions, the innermost in bit 0: 1 false. Codes run while all are true (0)
        .syntax unified
        .arm
        .section .text.run7, "ax"
        .global run7
run7:   ldr     r7, =0x00018800
        ldmia   r7, {r0, r1, r2}        @ id, n, started
        cmp     r2, #8                  @ RUNS
        blo     wait
        add     r8, r7, #16
        add     r9, r8, r1, lsl #3
        mov     r5, #0
        mov     r10, #0
        mov     r11, #0
        mov     r12, #0
loop:   cmp     r8, r9
        bhs     ran7
        ldmia   r8!, {r0, r1}
        mov     r2, r0, lsr #28
        cmp     r12, #0                 @ (the table's codes see it: eq, all true)
        add     pc, pc, r2, lsl #5      @ 8 instructions each
        nop
tab:                                    @ 0: a word
        bne     loop
        add     r3, r0, r10
        bic     r3, r3, #3
        movs    r2, r3, lsr #24
        bleq    low
        str     r1, [r3]
        b       loop
        .org    tab + 0x20
@ 1: a halfword
        bne     loop
        add     r3, r0, r10
        sub     r3, r3, #0x10000000
        bic     r3, r3, #1
        movs    r2, r3, lsr #24
        bleq    low
        strh    r1, [r3]
        b       loop
        .org    tab + 0x40
@ 2: a byte
        bne     loop
        add     r3, r0, r10
        sub     r3, r3, #0x20000000
        movs    r2, r3, lsr #24
        bleq    low
        strb    r1, [r3]
        b       loop
        .org    tab + 0x60
@ 3 to 6: if the second word is greater than, less than, equal to, not equal to the word at the address (0: at the offset)
        beq     word
        b       false
        .org    tab + 0x80
        beq     word
        b       false
        .org    tab + 0xA0
        beq     word
        b       false
        .org    tab + 0xC0
        beq     word
        b       false
        .org    tab + 0xE0
@ 7 to A: the same with a halfword, its bits masked that are set in the second word's upper half
        beq     half
        b       false
        .org    tab + 0x100
        beq     half
        b       false
        .org    tab + 0x120
        beq     half
        b       false
        .org    tab + 0x140
        beq     half
        b       false
        .org    tab + 0x160
@ B: offset = the word at the address + offset
        addeq   r3, r0, r10
        subeq   r3, r3, #0xB0000000
        biceq   r3, r3, #3
        ldreq   r10, [r3]
        b       loop
        .org    tab + 0x180
@ C
        and     r2, r0, #0x0F000000
        cmp     r2, #0x05000000
        beq     c5
        cmp     r12, #0
        beq     cx
        b       loop
        .org    tab + 0x1A0
@ D
        and     r2, r0, #0x0F000000
        adr     r3, dtab
        add     pc, r3, r2, lsr #19     @ (r12's comparison still stands)
        .org    tab + 0x1C0
        b       ecode
        .org    tab + 0x1E0
@ F: copies from the offset to the address
        bne     loop
        bic     r2, r0, #0xF0000000
        mov     r3, r10
        b       copy
        .org    tab + 0x200
dtab:   mov     r12, r12, lsr #1        @ D0: end of the last condition
        b       loop
        .org    tab + 0x220
        b       next                    @ D1: next round
        .org    tab + 0x240
        b       next                    @ D2: next round, or end of all
        .org    tab + 0x260
        moveq   r10, r1                 @ D3: offset
        b       loop
        .org    tab + 0x280
        addeq   r11, r11, r1            @ D4: data +
        b       loop
        .org    tab + 0x2A0
        moveq   r11, r1                 @ D5: data
        b       loop
        .org    tab + 0x2C0
        bne     loop                    @ D6: data to a word, offset + 4
        add     r3, r1, r10
        bic     r3, r3, #3
        movs    r2, r3, lsr #24
        bleq    low
        str     r11, [r3]
        add     r10, r10, #4
        b       loop
        .org    tab + 0x2E0
        bne     loop                    @ D7: a halfword, offset + 2
        add     r3, r1, r10
        bic     r3, r3, #1
        movs    r2, r3, lsr #24
        bleq    low
        strh    r11, [r3]
        add     r10, r10, #2
        b       loop
        .org    tab + 0x300
        bne     loop                    @ D8: a byte, offset + 1
        add     r3, r1, r10
        movs    r2, r3, lsr #24
        bleq    low
        strb    r11, [r3]
        add     r10, r10, #1
        b       loop
        .org    tab + 0x320
        addeq   r3, r1, r10             @ D9: data from a word
        biceq   r3, r3, #3
        ldreq   r11, [r3]
        b       loop
        .org    tab + 0x340
        addeq   r3, r1, r10             @ DA: a halfword
        biceq   r3, r3, #1
        ldrheq  r11, [r3]
        b       loop
        .org    tab + 0x360
        addeq   r3, r1, r10             @ DB: a byte
        ldrbeq  r11, [r3]
        b       loop
        .org    tab + 0x380
        addeq   r10, r10, r1            @ DC: offset +
        b       loop
        .org    tab + 0x3A0
        b       loop                    @ DD to DF: none
        .org    tab + 0x3C0
        b       loop
        .org    tab + 0x3E0
        b       loop

half:   bics    r3, r0, r2, lsl #28
        moveq   r3, r10
        bic     r3, r3, #1
        ldrh    r3, [r3]
        bic     r3, r3, r1, lsr #16
        mov     r1, r1, lsl #16
        mov     r1, r1, lsr #16
        sub     r2, r2, #4
        b       1f
word:   bics    r3, r0, r2, lsl #28
        moveq   r3, r10
        bic     r3, r3, #3
        ldr     r3, [r3]
1:      sub     r2, r2, #3
        cmp     r1, r3
        add     pc, pc, r2, lsl #3
        nop
        movls   r12, #1                 @ 3, 7: not greater
        b       loop
        movhs   r12, #1                 @ 4, 8: not less
        b       loop
        movne   r12, #1                 @ 5, 9: not equal
        b       loop
        moveq   r12, #1                 @ 6, A: equal
        b       loop
false:  mov     r12, r12, lsl #1        @ a condition inside a false one: false
        orr     r12, r12, #1
        b       loop

c5:     ldr     r3, [r7, #12]           @ C5: the frame counter + 1; true if its masked bits are the upper half
        add     r3, r3, #1
        str     r3, [r7, #12]
        cmp     r12, #0
        bne     false
        and     r3, r3, r1
        mov     r3, r3, lsl #16
        mov     r3, r3, lsr #16
        cmp     r3, r1, lsr #16
        movne   r12, #1
        b       loop
cx:     cmp     r2, #0                  @ C0: a loop starts
        moveq   r4, r1
        moveq   r5, r8
        moveq   r6, r12
        cmp     r2, #0x04000000         @ C4: offset = this code's address
        subeq   r10, r8, #8
        cmp     r2, #0x06000000         @ C6: the offset to an address
        bne     loop
        bic     r3, r1, #3
        movs    r2, r3, lsr #24
        bleq    low
        str     r10, [r3]
        b       loop
@ A store to 0x00xxxxxx does nothing on the DS (the ARM7's BIOS). Here this program, its stack and the save states' program lie
@ there, and a pointer code without its condition writes to 0 + something as long as the game has not set the pointer. Only the
@ list's own codes can be written (C4); any other address becomes 0, where nothing is written
low:    cmp     r3, r9
        movhs   r3, #0
        add     r2, r7, #16
        cmp     r3, r2
        movlo   r3, #0
        bx      lr
next:   cmp     r5, #0
        beq     1f
        mov     r12, r6
        subs    r4, r4, #1
        movhs   r8, r5
        bhs     loop
        mov     r5, #0
1:      cmp     r2, #0x02000000
        moveq   r10, #0
        moveq   r11, #0
        moveq   r12, #0
        b       loop

ecode:  sub     r3, r9, r8              @ E: the list's own bytes (no code; not past its end) to the address + offset
        cmp     r1, r3
        movhi   r1, r3
        mov     r3, r8
        add     r2, r1, #7
        bic     r2, r2, #7
        add     r8, r8, r2
        cmp     r12, #0
        bne     loop
        bic     r2, r0, #0xF0000000
        add     r2, r2, r10
copy:   adds    r0, r2, r1              @ (not over the top of the memory, and to 0x00xxxxxx as above: all in the list's codes)
        bhs     loop
        movs    r0, r2, lsr #24
        bne     3f
        cmp     r2, r9
        bhs     loop
        add     r0, r7, #16
        cmp     r2, r0
        blo     loop
        sub     r0, r9, r2
        cmp     r1, r0
        bhi     loop
3:      orr     r0, r2, r3              @ r1 bytes from r3 to r2, upwards: words while both are aligned
        tst     r0, #3
        bne     2f
1:      subs    r1, r1, #4
        ldrhs   r0, [r3], #4
        strhs   r0, [r2], #4
        bhi     1b
        beq     loop
        add     r1, r1, #4
2:      subs    r1, r1, #1
        ldrbhs  r0, [r3], #1
        strbhs  r0, [r2], #1
        bhi     2b
        b       loop

wait:   ldr     r3, =0x027FF880         @ the DS's menu first (cheat.h): its two messages, the game's code in the header's copy
        ldr     r1, [r3]
        cmp     r1, #7
        ldreq   r1, [r3, #4]
        cmpeq   r1, #6
        ldreq   r1, [r3, #0x58C]
        cmpeq   r1, r0
        addeq   r2, r2, #1
        streq   r2, [r7, #8]
        b       ran7
        .ltorg
