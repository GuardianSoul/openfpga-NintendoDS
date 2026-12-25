/* cheat.nds, ARM7: FIQ on, as games run; loops that hold a value in every register and the flags, ARM and Thumb in turn */
#include "../common/ds.h"
#include "../common/ipc.h"

#define SLED(nops) asm volatile( \
    "stmfd sp!, {r4-r11, lr}\n mov r12, %0\n str sp, [r12, #64]\n str %1, [r12, #68]\n" \
    "mov r0, #0x10\n mov r1, #0x11\n mov r2, #0x12\n mov r3, #0x13\n mov r4, #0x14\n mov r5, #0x15\n mov r6, #0x16\n mov r7, #0x17\n" \
    "mov r8, #0x18\n mov r9, #0x19\n mov r10, #0x1A\n mov r11, #0x1B\n ldr lr, [r12, #68]\n msr cpsr_f, lr\n mov lr, #0x1E\n" nops \
    "stmia r12, {r0-r11}\n str lr, [r12, #48]\n str sp, [r12, #52]\n mrs r0, cpsr\n str r0, [r12, #56]\n str r12, [r12, #60]\n ldmfd sp!, {r4-r11, lr}\n" \
    :: "r"(s), "r"(f) : "r0", "r1", "r2", "r3", "r12", "cc", "memory")
#define ARM_NOPS ".rept 400\n nop\n .endr\n"
/* (Thumb: into it with lr as the way, set again inside; back with bx pc, whose next halfword is not run) */
#define THUMB_NOPS "adr lr, 1f + 1\n bx lr\n .thumb\n .balign 4\n 1: .rept 400\n nop\n .endr\n .balign 4\n bx pc\n nop\n .arm\n mov lr, #0x1E\n"

static volatile u32 s[20];

int main(void)
{
    u32 bad = 0, loops = 0;
    MB->val[5] = R32(0x0001880C);       /* the list's frame counter (C5): it outlives a restart of the DS */
    MB->cmd = 0; MB->ack = 0;
    IPCSYNC = A7_READY << 8;
    asm volatile("msr cpsr_c, #0x9F");  /* IRQ off, FIQ on: no DS software turns it off */
    while (!MB->cmd)
    {
        u32 f = (loops * 7 & 15) << 28;
        for (int i = 0; i < 20; i++) s[i] = 0;
        if (loops & 1) SLED(THUMB_NOPS); else SLED(ARM_NOPS);
        for (u32 i = 0; i < 12; i++) bad += s[i] != 0x10 + i;
        bad += s[12] != 0x1E; bad += s[13] != s[16]; bad += (s[14] & 0xF00000FF) != (f | 0x9F); bad += s[15] != (u32)s;
        loops++;
    }
    MB->val[0] = bad; MB->val[1] = loops;
    MB->val[2] = R32(0x0380A000);
    u32 w = R32(0x00018804);
    R32(0x00018804) = ~w; R8(0x00018805) = 0x5A;
    MB->val[3] = R32(0x00018804); MB->val[4] = w;
    MB->ack = MB->cmd;
#ifdef RESTART
    while (MB->cmd == 1) ;
    if (MB->cmd == 2)
    {
#define PM(v, c) do { while (R16(0x040001C0) & 0x80) ; R16(0x040001C0) = (c); R16(0x040001C2) = (v); while (R16(0x040001C0) & 0x80) ; } while (0)
        PM(0, 0x8802); PM(0x40, 0x8002);        /* the power manager's register 0, bit 6: off */
    }
#endif
    for (;;) ;
}
