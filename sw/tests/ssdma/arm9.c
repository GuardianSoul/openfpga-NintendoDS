/* ssdma.nds: a save state taken while DMAs of both CPUs write registers (docs/results/dma-ds-rate-20261222, "The save path").
   ARM9: DMA0 at every VBlank and DMA1 at every HBlank into the display's registers, DMA2 at every HBlank one word to main RAM
   (it tells that HBlank DMA still runs), DMA3 at once, over and over, 40 registers a run: the save states' copies of the
   registers (nds_fabric SS_Q) meet a full queue. Every second run of DMA3 copies 40 words in main RAM instead, over words the
   ARM9 has just written with STMs, and is compared: words gathered for a block (nds_fabric DMA_WG, A9_WG) when the save comes. ARM7 the same into the sound channels. FIQ is on, as in games: the save
   program comes in at a VBlank, where DMA0 starts too. The bench asks for the save (+ss_rom); the ROM goes on to FRAMES. */
#include "../common/con.h"
#include "../common/results.h"
#include "../common/ipc.h"

#define FRAMES 10u
#define NT 32u
static u32 t9[NT][40] __attribute__((aligned(32)));             /* 0x04000010-0xAF, a set of values per run */
static u32 th[192][8] __attribute__((aligned(32)));             /* the HBlanks' */
static u32 tn[256] __attribute__((aligned(32)));                /* 1, 2, 3 ... */
static u32 t7[NT][64] __attribute__((aligned(32)));             /* ARM7: the sound channels, none started */
static u32 tc[4][48] __attribute__((aligned(32)));              /* the copies, from a line's start or a word after it */
static volatile u32 hb;
static u32 rnd(void) { static u32 s = 0x1234567; s ^= s << 13; s ^= s >> 17; s ^= s << 5; return s; }
static u32 sum(void) { u32 s = 0; const u32* p = &t9[0][0]; for (u32 i = 0; i < NT * 40; i++) s = (s << 1 | s >> 31) ^ p[i];
                       p = &t7[0][0]; for (u32 i = 0; i < NT * 64; i++) s = (s << 1 | s >> 31) ^ p[i]; return s; }

static void fill(u32* d, u32 v)                                 /* 48 words, six STMs of 8 */
{
    register u32 a __asm__("r2") = v, b __asm__("r3") = ~v, c __asm__("r4") = v + 1, e __asm__("r5") = v + 2,
                 f __asm__("r6") = v + 3, g __asm__("r7") = v + 4, h __asm__("r8") = v + 5, i __asm__("r9") = v + 6;
    for (u32 n = 0; n < 6; n++) __asm__ volatile("stmia %0!, {r2-r9}" : "+r"(d) : "r"(a), "r"(b), "r"(c), "r"(e), "r"(f), "r"(g), "r"(h), "r"(i) : "memory");
}

int main(void)
{
    con_init();
    for (u32 n = 0; n < NT; n++)
    {
        for (u32 i = 0; i < 40; i++) t9[n][i] = i >= 20 && i < 24 ? 0 : rnd();      /* (not the 3D control, capture, the display FIFO) */
        for (u32 i = 0; i < 64; i++) t7[n][i] = i & 3 ? rnd() : rnd() & 0x7FFFFFFF;
    }
    for (u32 n = 0; n < 192; n++) for (u32 i = 0; i < 8; i++) th[n][i] = rnd();
    for (u32 i = 0; i < 256; i++) tn[i] = i + 1;
    res_begin("SSDMA", 8);
    RESULT->magic = 0;
    MB->arg[3] = 0; MB->arg[0] = (u32)t7; MB->arg[1] = (u32)tn; MB->arg[2] = NT;
    int up = a7_wait_ready();
    u32 s0 = sum(), frames = 0, runs = 0, hbad = 0, stuck = 0, a7bad = 0, last7 = 0, cbad = 0, copies = 0;
    __asm__ volatile("msr cpsr_c, #0x9F");                       /* FIQ on: the save program's way in */
    MB->arg[3] = 0x5AFE;
    RESULT->magic = RESULT_MAGIC;                                /* the bench may ask now */
    while (VCOUNT != 200) ;
    while (frames < FRAMES)
    {
        u32 k = frames % NT;
        if (frames > 1) { if (hb != 192) hbad++; }
        DMA_CNT(0) = 0; DMA_CNT(1) = 0; DMA_CNT(2) = 0;
        DMA_SAD(1) = (u32)th; DMA_DAD(1) = 0x04000010;
        DMA_CNT(1) = DMA_ENABLE | DMA_32BIT | DMA_REPEAT | 2u << 27 | 3u << 21 | 8;
        DMA_SAD(2) = (u32)tn; DMA_DAD(2) = (u32)&hb;
        DMA_CNT(2) = DMA_ENABLE | DMA_32BIT | DMA_REPEAT | 2u << 27 | 2u << 21 | 1;
        DMA_SAD(0) = (u32)t9[k]; DMA_DAD(0) = 0x04000010;
        DMA_CNT(0) = DMA_ENABLE | DMA_32BIT | 1u << 27 | 40;
        u32 in = 0;
        for (;;)                                                 /* until the next frame's line 200 */
        {
            const u32* from = t9[runs % NT];
            u32* to = runs & 1 ? &tc[(runs >> 1) & 3][(runs >> 3) & 1] : 0;
            if (to) fill(tc[(runs >> 1) & 3], runs);
            DMA_SAD(3) = (u32)from; DMA_DAD(3) = to ? (u32)to : 0x04000010;
            DMA_CNT(3) = DMA_ENABLE | DMA_32BIT | 40;
            if (DMA_CNT(3) & DMA_ENABLE) { u32 w = 0; while ((DMA_CNT(3) & DMA_ENABLE) && w < 100000) w++; if (w >= 100000) stuck++; }
            if (to)                                              /* the copy, and the STM's words around it */
            {
                const volatile u32* q = to;
                for (u32 i = 0; i < 40; i++) if (q[i] != from[i]) cbad++;
                if (q[40] != (((runs >> 3) & 1) ? ~runs : runs)) cbad++;
                copies++;
            }
            runs++;
            u32 v = VCOUNT;
            if (v < 192) in = 1; else if (in && v >= 200) break;
        }
        frames++;
        if (frames > 2 && MB->val[1] == last7) a7bad++;
        last7 = MB->val[1];
    }
    for (u32 i = 0; i < 4; i++) DMA_CNT(i) = 0;
    MB->cmd = 1; WAIT_UNTIL(MB->ack == 1, 4);
    res_check(0, "A7 UP", up, 1);
    res_check(1, "TABLES", sum(), s0);
    res_record(2, "HB BAD", hbad, hbad <= 2);                    /* (the frame the save cut, and the next: SAD starts over) */
    res_check(3, "STUCK", stuck, 0);
    res_check(4, "A7 BAD", a7bad, 0);
    res_record(5, "RUNS", runs, MB->ack == 1);
    res_check(6, "COPY BAD", cbad, 0);
    res_record(7, "COPIES", copies, copies > 100);
    res_finish();
    for (;;) ;
}
