/* dssleep.nds, ARM7: sleeps (HALTCNT C0h) as games do and says what its own timers and the sound did meanwhile. */
#include "../common/ds.h"
#include "../common/ipc.h"
#define HALTCNT R8(0x04000301)
#define KEYCNT  R16(0x04000132)
#define LID     (R16(0x04000136) & 0x80)
#define IRQ_KEY 0x1000u
#define IRQ_LID (1u << 22)
static u32 now(void) { u32 h = TM_CNT_L(1), l = TM_CNT_L(0), k = TM_CNT_L(1); if (h != k) { l = TM_CNT_L(0); h = k; } return h << 16 | l; }
static int line(u32 n) { u32 f = 0; while (VCOUNT == n) ; while (VCOUNT != n) if (++f > 4000000) return 0; return 1; }
/* halt: C0h or 80h until one of ie; val: 0 cycles asleep, 1 IF & ie, 2 the one-shot still plays */
static void rest(u32 how, u32 ie)
{
    MB->val[3] = 0;
    IME = 0; IE = 0; IF = ~0u;
    /* a one-shot of 4 frames, silent: about 2,190 samples of 1,024 cycles */
    R16(0x04000500) = 0x8000; R32(0x04000400) = 0; R32(0x04000404) = 0x02300000; R32(0x04000408) = (u16)-512; R32(0x0400040C) = 548;
    R32(0x04000400) = 0x90000000;
    KEYCNT = 0x43FF;
    if (how != 0x81) IF = ~0u;                                   /* (81h: a sleep with its interrupt already there) */
    else { how = 0xC0; TM_CNT_L(2) = 0xFFF0; TM_CNT_H(2) = 0xC0; for (u32 t = now(); now() - t < 200;) ; TM_CNT_H(2) = 0; }
    if (how == 0x80) { TM_CNT_L(2) = (u16)-20000; TM_CNT_H(2) = 0xC0; }
    MB->sub = 1;                                                 /* the ARM9 counts from here */
    for (u32 t = now(); now() - t < 1000;) ;
    IE = ie;
    u32 t0 = now();
    HALTCNT = (u8)how;
    __asm__ volatile("nop; nop");
    u32 t1 = now();
    MB->sub = 2;
    MB->val[0] = t1 - t0; MB->val[1] = IF & ie; MB->val[2] = R32(0x04000400) >> 31;
    IE = 0; TM_CNT_H(2) = 0; KEYCNT = 0; IF = ~0u;
    R32(0x04000400) = 0;
}
int main(void)
{
    MB->cmd = 0; MB->ack = 0; MB->sub = 0;
    POWCNT1 = 1;
    TM_CNT_H(0) = 0; TM_CNT_H(1) = 0; TM_CNT_L(0) = 0; TM_CNT_L(1) = 0; TM_CNT_H(1) = 0x84; TM_CNT_H(0) = 0x80;
    __asm__ volatile("msr cpsr_c, #0x9F");                       /* FIQ on, the save program's way in */
    IPCSYNC = A7_READY << 8;
    for (u32 last = 0;;)
    {
        u32 c = MB->cmd;
        if (c == last || !c) continue;
        u32 a = MB->arg[0], n = MB->arg[1];
        if (a == 1)                                              /* the lid closes within n frames, and opens */
        {
            u32 f = 0; while (!LID && f < n) { line(20); f++; }
            MB->val[4] = LID != 0;
            if (LID) { line(20); rest(0xC0, IRQ_LID); }
        }
        if (a == 2) { line(20); rest(0xC0, IRQ_KEY); }           /* a key */
        if (a == 3) { line(20); rest(0x81, 1u << 5); }           /* its interrupt is there already */
        if (a == 4) { line(20); rest(0x80, 1u << 5); }           /* a halt, not a sleep: timer 2 ends it */
        if (a == 5)                                              /* n frames as a game: asleep whenever the lid is closed */
        {
            u32 z = 0;
            for (u32 f = 0; f < n; f++) { line(20); if (LID) { rest(0xC0, IRQ_LID | IRQ_KEY); z++; } }
            MB->val[5] = z;
        }
        last = c; MB->ack = c;
    }
}
