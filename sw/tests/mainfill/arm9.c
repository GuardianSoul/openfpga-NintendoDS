/* mainfill.nds, ARM9: DMA3 into main RAM: fills and copies from VRAM and main RAM, 16- and 32-bit, of 1-130 units from any
   alignment, read back with 16 words before and after (nds_fabric DMA_WG gathers such writes into 8-word blocks). The ARM7 uses
   main RAM all the time and the 3D engine draws, so its polygon store shares the PSRAM. Then the time of 1,024 units a kind,
   in clocks of the 33.5 MHz bus x 100 a unit (the DS: fill 205 and 307; VRAM 205 and 408), measured beside the ARM7's traffic. */
#include "../common/con.h"
#include "../common/results.h"
#include "../common/ipc.h"

#define GX(o)  R32(0x04000400 + (o))
#define BUF    0x02200000u
#define SRC    0x02280000u
#define VRAM_D 0x06860000u
#ifndef RUNS
#define RUNS   160u
#endif

static u32 rs = 0x13579BDF;
static u32 rnd(u32 m) { rs = rs * 1664525u + 1013904223u; return (rs >> 8) % m; }
static void vtx(s32 x, s32 y) { GX(0x08C) = (u32)(x & 0xFFFF) | (u32)y << 16; GX(0x08C) = 0; }
static void scene(void)
{
    GX(0x040) = 0; GX(0x054) = 0; GX(0x040) = 2; GX(0x054) = 0;
    GX(0x0A4) = 31u << 16 | 3u << 6; GX(0x100) = 1;
    for (s32 i = 0; i < 24; i++) { GX(0x080) = 0x1F << 5 * (i % 3); vtx(-4096 + 64 * i, -4096); vtx(4095, -4096); vtx(4095, 4095 - 64 * i); vtx(-4096, 4095); }
    GX(0x104) = 0; GX(0x140) = 0;
}
static void dma3(u32 s, u32 d, u32 ctl)
{
    DMA_SAD(3) = s; DMA_DAD(3) = d; DMA_CNT(3) = ctl | DMA_ENABLE;
    while (DMA_CNT(3) & DMA_ENABLE) ;
}
static u32 timed(u32 s, u32 d, u32 ctl)
{
    TM_CNT_H(0) = 0; TM_CNT_L(0) = 0; TM_CNT_H(0) = TM_ENABLE;
    dma3(s, d, ctl | 1024);
    u32 t = TM_CNT_L(0);
    return t * 100 / 1024;
}

int main(void)
{
    con_init();
    VRAMCNT(3) = 0x80;                                           /* bank D: LCDC */
    POWCNT1 = 0x820F; R16(0x04000060) = 0; R32(0x04000350) = 31u << 16; R16(0x04000354) = 0x7FFF; GX(0x180) = 191u << 24 | 255u << 16;
    volatile u16 *v = (volatile u16 *)VRAM_D, *m = (volatile u16 *)SRC;
    for (u32 i = 0; i < 1024; i++) { v[i] = (u16)(i * 0x9E37u + 0x1234); m[i] = (u16)(i * 0x6D2Bu + 0x4321); }
    res_begin("MAINFILL", 12);
    u32 bad = 0, guard = 0, units = 0;
    for (u32 r = 0; r < RUNS; r++)
    {
        u32 w32 = rnd(2), n = 1 + rnd(rnd(2) ? 130 : 20), kind = rnd(3), so = rnd(64), hw = w32 ? 2 : 1;
        u32 dst = BUF + 64 + (rnd(2) ? 0 : w32 ? 4 * rnd(16) : 2 * rnd(32)), f = rnd(0x10000) << 16 | rnd(0x10000);
        volatile u16 *d = (volatile u16 *)dst;
        if (r % 8 == 0) scene();
        for (u32 i = 0; i < 16 + (32 + n * hw + 31) / 2; i++) R32(BUF + 4 * i) = 0xEEEE0000u + i * 0x10001u;      /* (even words: whole) */
        if (w32) so &= ~1u;
        DMA_FILL(3) = f;
        dma3(kind == 0 ? 0x040000ECu : (kind == 1 ? VRAM_D : SRC) + 2 * so, dst, (w32 ? DMA_32BIT : 0) | (kind == 0 ? DMA_SRC_FIX : 0) | n);
        for (u32 i = 0; i < n * hw; i++)
        {
            u16 e = kind == 0 ? (w32 && (i & 1) ? (u16)(f >> 16) : (u16)f) : kind == 1 ? (u16)((so + i) * 0x9E37u + 0x1234) : (u16)((so + i) * 0x6D2Bu + 0x4321);
            if (d[i] != e) bad++;
        }
        for (u32 a = dst - 32; a < dst; a += 2) { u32 i = (a - BUF) / 4, e = 0xEEEE0000u + i * 0x10001u; if (R16(a) != (u16)(a & 2 ? e >> 16 : e)) guard++; }
        for (u32 a = dst + 2 * n * hw, k = 0; k < 16; k++, a += 2) { u32 i = (a - BUF) / 4, e = 0xEEEE0000u + i * 0x10001u; if (R16(a) != (u16)(a & 2 ? e >> 16 : e)) guard++; }
        units += n;
    }
    res_check(0, "WRONG", bad, 0);
    res_check(1, "GUARD", guard, 0);
    res_check(2, "ARM7 WRONG", MB->val[1], 0);
    res_record(3, "UNITS", units, units > RUNS * 6 && MB->val[2] > 4);
    res_record(4, "FILL16", timed(0x040000ECu, BUF, DMA_SRC_FIX), 1);
    res_record(5, "FILL32", timed(0x040000ECu, BUF, DMA_SRC_FIX | DMA_32BIT), 1);
    res_record(6, "VRAM16", timed(VRAM_D, BUF, 0), 1);
    res_record(7, "VRAM32", timed(VRAM_D, BUF, DMA_32BIT), 1);
    /* the same with the ARM7 out of main RAM and an empty 3D frame: the DMA's own cost, as the DS column was measured */
    IPCSYNC = 1 << 8; GX(0x140) = 0; for (u32 i = 0; i < 3; i++) wait_vblank();
    u32 r7 = MB->val[2]; wait_vblank();
    res_record(8, "Q FILL16", timed(0x040000ECu, BUF, DMA_SRC_FIX), MB->val[2] == r7);
    res_record(9, "Q FILL32", timed(0x040000ECu, BUF, DMA_SRC_FIX | DMA_32BIT), 1);
    res_record(10, "Q VRAM16", timed(VRAM_D, BUF, 0), 1);
    res_record(11, "Q VRAM32", timed(VRAM_D, BUF, DMA_32BIT), 1);
    res_finish();
    for (;;) ;
}
