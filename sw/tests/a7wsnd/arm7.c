/* a7wsnd.nds, ARM7: sound channel 0 loops 32 bytes of the ARM7's own WRAM while the ARM7 loads or stores a word there, a capture
   writes to main RAM beside it (wramarb.nds's sound cases, which stopped NDSPlay108 on the Pocket). The ARM9 sends 1 + case.
   Case: bit 0 stores, bits 3:1 the channel's source: 0 none, 1 the ARM7's own line, 2 the next line, 3 the shared WRAM, 4 main RAM. */
#include "../common/ds.h"
#include "../common/ipc.h"
#define W ((volatile u32 *)0x03804000)
#define CAP 0x02320000u
#define ZERO 0x02310000u
#define X8(s) s "\n" s "\n" s "\n" s "\n" s "\n" s "\n" s "\n" s "\n"
extern char _start[];
static u32 now(void)
{
    u16 h = TM_CNT_L(1), l = TM_CNT_L(0), h2 = TM_CNT_L(1);
    if (h != h2) { l = TM_CNT_L(0); h = h2; }
    return (u32)h << 16 | l;
}
__attribute__((noinline)) static u32 loads(volatile u32 *p, u32 n)
{
    u32 s;
    __asm__ volatile("mov r0,#0\n1:\n" X8("ldr r1,[%2]\neor r0,r1,r0,ror #1") "subs %0,%0,#1\nbne 1b\nmov %1,r0" : "+r"(n), "=r"(s) : "r"(p) : "r0", "r1", "cc", "memory");
    return s;
}
__attribute__((noinline)) static u32 stores(volatile u32 *p, u32 n)
{
    u32 s;
    __asm__ volatile("mov r0,#0\nmov r1,#0x1300\n1:\n" X8("str r1,[%2]\neor r1,r1,#0x100\neor r0,r1,r0,ror #1") "subs %0,%0,#1\nbne 1b\nmov %1,r0"
                     : "+r"(n), "=r"(s) : "r"(p) : "r0", "r1", "cc", "memory");
    return s;
}

int main(void)
{
    static const u32 from[5] = { 0, 0x03804000, 0x03804020, 0x037FF800, ZERO + 64 };
    MB->val[0] = (u32)_start;
    TM_CNT_H(0) = 0; TM_CNT_H(1) = 0; TM_CNT_L(0) = 0; TM_CNT_L(1) = 0; TM_CNT_H(1) = 0x84; TM_CNT_H(0) = 0x80;
    IPCSYNC = A7_READY << 8;
    for (u32 last = 0;;)
    {
        u32 cmd = MB->cmd;
        if (cmd == last) continue;
        last = cmd;
        u32 c = cmd - 1, src = from[c >> 1 & 7];
        for (int i = 0; i < 16; i++) W[i] = 0x12341234u + (i >> 3) * 0x11111111u + (i & 7);
        for (int i = 0; i < 32; i++) R32(ZERO + 4 * i) = 0;
        R16(0x04000304) = 1;
        for (int i = 0; i < 16; i++) R32(0x04000400 + 16 * i) = 0;
        R16(0x04000500) = 0x807F;
        R32(0x04000414) = ZERO; R16(0x04000418) = (u16)-128; R16(0x0400041A) = 0; R32(0x0400041C) = 8; R32(0x04000410) = 0xA8000000u;
        if (src) { R32(0x04000404) = src; R16(0x04000408) = (u16)-16; R16(0x0400040A) = 0; R32(0x0400040C) = 8; R32(0x04000400) = 0xA8200000u | 127; }
        R32(0x04000510) = CAP; R16(0x04000514) = 512; R8(0x04000508) = 0x84;
        u32 t = now(); while (now() - t < 2048) ;
        t = now();
        MB->val[1] = (c & 1 ? stores : loads)(W, 32);
        MB->val[2] = now() - t;
        MB->val[3] = W[0];
        while (R8(0x04000508) & 0x80) if (now() - t > 3000000) { MB->val[3] = 0xDEAD; break; }
        R8(0x04000508) = 0; R32(0x04000400) = 0; R32(0x04000410) = 0; R16(0x04000500) = 0;
        MB->ack = cmd;
    }
}
