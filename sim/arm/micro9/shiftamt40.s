.syntax unified
.arm
.include "cp15.inc"
.global _start
_start: msr cpsr_c,#0xD3
 CP15_REGIONS
 CP15_ENABLE
 ldr r0,=k
 mov r1,#0x800
 ldr r2,=e
1: ldr r3,[r0],#4
 str r3,[r1],#4
 cmp r0,r2
 blo 1b
 mov r9,#40
 mov lr,pc
 mov pc,#0x800
 mov r0,#0
 ldr r1,=0x0F000000
 str r0,[r1]
2: b 2b
.ltorg
k: mov r1,#0
 mov r3,#1
 b 3f
 .ltorg
 .align 5
3:
.rept 64
add r1,r1,#1
mov r2,r3,lsl r1
.endr
 subs r9,r9,#1
 bne 3b
 mov pc,lr
 .ltorg
e:
