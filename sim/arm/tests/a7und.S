    .syntax unified
    .arm
    .org 0
    b main
    b und_h                  @ 0x04: undefined
    b .                      @ 0x08: SWI
    b .
    b .
    b .
    b .                      @ 0x18: IRQ
    b .
und_h:
    mov r3, #0x1000
    str lr, [r3]             @ trapped: the return address
    b .
main:
    movs r0, #ZVAL           @ ZVAL 1: Z clear, 0: Z set
    ldr r1, =th + 1
    bx r1
    .thumb
    .align 2
th:
    .hword UND
    movs r3, #0x80
    lsls r3, r3, #5
    adds r3, #4
    str r3, [r3]             @ fell through: 0x1004
    b .
    .pool
