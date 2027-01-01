/* dssleep.nds: the DS's sleep (HALTCNT C0h, nds_top SLEEP_DS, ds-rules R436). While the ARM7 sleeps, the ARM9's loop, both CPUs' timers, the
   display's interrupts and HBlank DMA and the sound stand still, and all go on after it. A halt (80h) stops the ARM7 alone. The bench closes and
   opens the lid (tb_ds --lid 8 20) and presses a key later (--keys "34 36 A"). Without a lid closed (the Pocket's bench) only the last part runs:
   40 frames as a game, asleep whenever the lid is closed, as it is for a save state and a load. */
#include "../common/con.h"
#include "../common/results.h"
#include "../common/ipc.h"
#define LOG(i) R16(0x023E0000 + 2 * (i))                        /* HBlank DMA's log: VCOUNT at each */
static u32 now(void) { u32 h = TM_CNT_L(1), l = TM_CNT_L(0), k = TM_CNT_L(1); if (h != k) { l = TM_CNT_L(0); h = k; } return h << 16 | l; }
static u32 t9, loops, irqs, dmas, seq;
static void log_on(void) { DMA_SAD(2) = 0x04000006; DMA_DAD(2) = 0x023E0000; DMA_CNT(2) = DMA_ENABLE | DMA_REPEAT | DMA_SRC_FIX | 2u << 27 | 1; }
static void log_clear(u32 n) { DMA_CNT(2) = 0; for (u32 i = 0; i < n; i++) LOG(i) = 0xFFFF; }
static u32 log_n(u32 n) { u32 i = 0; DMA_CNT(2) = 0; while (i < n && LOG(i) != 0xFFFF) i++; return i; }
/* the command, and what went on here from the ARM7's word before the sleep to its word after it */
static int run(u32 a, u32 n)
{
    u32 c = ++seq, ph = 0, t0 = 0, lim = 0;
    log_clear(4096);
    IME = 0; IE = 0x7; DISPSTAT = 0x38 | 100 << 8;
    t9 = loops = irqs = dmas = 0;
    MB->arg[0] = a; MB->arg[1] = n; MB->sub = 0; MB->cmd = c;
    while (MB->ack != c)
    {
        u32 s = MB->sub, t = now();
        if (s == 1 && !ph) { ph = 1; log_on(); IF = 7; t0 = now(); }
        if (s == 1) loops++;
        if (s == 2 && ph == 1) { ph = 2; irqs = IF & 7; t9 = t - t0; dmas = log_n(4096); }
        if (a != 5 && ++lim > 20000000) return 0;
    }
    IE = 0; DISPSTAT = 0;
    return 1;
}
/* one frame after it: the VBlank interrupt comes, 192 HBlank DMAs, both timers at their rate */
static int after(void)
{
    u32 ok = 1;
    IF = 7; DISPSTAT = 8;
    while (VCOUNT != 200) ;
    u32 t = now(); IF = 7;
    log_clear(300); log_on();
    while (VCOUNT == 200) ;
    while (VCOUNT != 200) ;
    t = now() - t;
    u32 n = log_n(300);
    ok &= (IF & 1) && t > 560190 - 300 && t < 560190 + 300 && n == 192;
    DISPSTAT = 0;
    return ok ? 1 : (int)(0x80000000u | n << 20 | (t & 0xFFFFF));
}
int main(void)
{
    con_init(); res_begin("DSSLEEP", 16); RESULT->magic = 0;
    TM_CNT_H(0) = 0; TM_CNT_H(1) = 0; TM_CNT_L(0) = 0; TM_CNT_L(1) = 0; TM_CNT_H(1) = 0x84; TM_CNT_H(0) = 0x80;
    a7_wait_ready();
    __asm__ volatile("msr cpsr_c, #0x9F");
    RESULT->magic = RESULT_MAGIC;
    int ok = run(1, 14), closed = MB->val[4];
    if (closed)
    {
        /* the DS: the ARM9 had 2,120 cycles in a sleep, of which 2,000 were the program's wait; here the wait is 1,000 */
        res_record(0, "LID ARM7 CYCLES", MB->val[0], ok && MB->val[0] < 400);
        res_record(1, "LID WOKE BY", MB->val[1], MB->val[1] == 1u << 22);
        res_record(2, "LID ARM9 CYCLES", t9, t9 < 4000);
        res_record(3, "LID ARM9 LOOPS", loops, loops > 0 && loops < 200);
        res_record(4, "LID DISPLAY IRQS", irqs & 5, !(irqs & 5));
        res_record(5, "LID HBLANK DMAS", dmas, dmas < 5);
        res_record(6, "LID SOUND BUSY", MB->val[2], MB->val[2] == 1);
        res_check(7, "AFTER", (u32)after(), 1);
        ok = run(2, 0);
        res_record(8, "KEY ARM7 CYCLES", MB->val[0], ok && MB->val[0] < 400 && t9 < 4000);
        res_record(9, "KEY WOKE BY", MB->val[1], MB->val[1] == 0x1000);
        res_check(10, "AFTER", (u32)after(), 1);
        ok = run(3, 0);
        res_record(11, "IRQ BEFORE", MB->val[0], ok && MB->val[0] < 400 && MB->val[1] == 0x20);
        ok = run(4, 0);
        res_record(12, "HALT ARM7", MB->val[0], ok && MB->val[0] > 15000 && MB->val[0] < 21000);
        res_record(13, "HALT ARM9", t9, t9 > 15000 && t9 < 24000 && loops > 100);
    }
    else for (int i = 0; i < 14; i++) res_record(i, "NO LID", 0, 1);
    ok = run(5, closed ? 2 : 40);
    res_record(14, "AS A GAME, SLEEPS", MB->val[5], ok);
    res_check(15, "AFTER", (u32)after(), 1);
    res_finish();
    for (;;) wait_vblank();
}
