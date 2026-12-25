/* capstale.nds: does the ARM9 see a captured word, or keep an old one? (docs/results/dma-ds-rate-20261222, "A read of a line that
   is being captured"; ds-probes' cap_write polls with nothing between its reads and never saw the word on 0.6.0's core.)
   Every frame is a 256 x 192 capture of a new backdrop color into bank D; every eighth line one word of it is read over and over
   from the line before until it is new or three lines have passed. A word still old then is read again after reads of other lines:
   From frame 2 on the 3D engine renders behind it (hidden by an empty window): its line buffer shares the SDRAM write FIFO with the
   capture. The lines take turns at three polling speeds. new now = the read line was STALE (nds_vram kept the old words); still old = LOST (not captured). The DS: 0 and 0. */
#include "../common/con.h"
#include "../common/results.h"
#include "../common/ipc.h"

#define FRAMES 6u
#define PLAIN 2u                                                 /* frames without 3D */
#define GX(o)          R32(0x04000400 + (o))
#define DISPCAP     R32(0x04000064)
#define PAL_A       ((volatile u16 *)0x05000000)
#define CAP         ((volatile u32 *)0x06860000)
#define COLOR(f)    ((0x0421u * ((f) + 3)) & 0x7FFF)

static void vtx(s32 x, s32 y) { GX(0x08C) = (u32)(x & 0xFFFF) | (u32)y << 16; GX(0x08C) = 0; }
static void scene(void)                                          /* three quads over the whole screen */
{
    GX(0x040) = 0; GX(0x054) = 0; GX(0x040) = 2; GX(0x054) = 0;
    GX(0x0A4) = 31u << 16 | 3u << 6; GX(0x100) = 1;
    for (u32 i = 0; i < 3; i++) { GX(0x080) = 0x1F << 5 * i; vtx(-4096, -4096); vtx(4095, -4096); vtx(4095, 4095); vtx(-4096, 4095); }
    GX(0x104) = 0; GX(0x140) = 0;
}

#define NOP4 __asm__ volatile("nop\nnop\nnop\nnop")
static u32 poll(volatile u32 *w, u32 want, u32 end, u32 gap)
{
    for (;;)
    {
        if (gap == 0) { for (u32 i = 0; i < 64; i++) if (*w == want) return 1; }
        else if (gap == 1) { for (u32 i = 0; i < 32; i++) { if (*w == want) return 1; NOP4; NOP4; NOP4; } }
        else for (u32 i = 0; i < 16; i++) { if (*w == want) return 1; for (u32 k = 0; k < 6; k++) { NOP4; NOP4; } }
        u32 v = VCOUNT;
        if (v >= end && v < 200) return *w == want;
    }
}

int main(void)
{
    con_init();
    VRAMCNT(3) = 0x80;                                           /* bank D: LCDC */
    for (u32 i = 0; i < 0x6000; i++) CAP[i] = 0;
    POWCNT1 = 0x820F;
    R16(0x04000060) = 0; R32(0x04000350) = 31u << 16; R16(0x04000354) = 0x7FFF; GX(0x180) = 191u << 24 | 255u << 16;
    R16(0x04000040) = 0; R16(0x04000044) = 0; R16(0x0400004A) = 0;                       /* window 0 empty, nothing outside it */
    DISPCNT_A = 1u << 16;                                        /* graphics, no layers: the backdrop */
    res_begin("CAPSTALE", 5);
    RESULT->magic = 0;
    u32 tries = 0, stale = 0, lost = 0, rows = 0, st3 = 0;
    while (VCOUNT != 200) ;
    RESULT->magic = RESULT_MAGIC;
    for (u32 f = 0; f < FRAMES; f++)
    {
        u32 c = COLOR(f) | 0x8000, want = c | c << 16;
        while (VCOUNT != 200) ;
        PAL_A[0] = (u16)COLOR(f);
        if (f >= PLAIN) DISPCNT_A = 1u << 16 | 1u << 13 | 1u << 8 | 1u << 3;      /* BG0 = 3D, window 0 on: all hidden */
        if (f + 1 >= PLAIN) scene();
        DISPCAP = 1u << 31 | 3u << 20 | 3u << 16 | 16;           /* source A, bank D, 256 x 192 */
        for (u32 l = 7; l < 188; l += 8)
        {
            volatile u32 *w = CAP + l * 128 + (l * 5 & 0x78) + (l >> 3 & 7);
            while (VCOUNT != l - 1) ;
            tries++;
            if (poll(w, want, l + 3, (l >> 3) % 3)) continue;
            volatile u32 *o = l < 96 ? w + 4096 : w - 4096;      /* (other lines of both sets, in bank D) */
            (void)o[0]; (void)o[8]; (void)o[1024]; (void)o[1032];
            if (*w == want) { stale++; if (f >= PLAIN) st3++; } else lost++;
        }
        while (DISPCAP >> 31) ;
        for (u32 l = 0; l < 192; l++) if (CAP[l * 128 + 5] == want && CAP[l * 128 + 126] == want) rows++;
    }
    res_record(0, "TRIES", tries, tries == FRAMES * 23);
    res_check(1, "STALE", stale, 0);
    res_check(2, "LOST", lost, 0);
    res_check(3, "ROWS", rows, FRAMES * 192);
    res_record(4, "STALE 3D", st3, st3 == 0);
    res_finish();
    for (;;) ;
}
