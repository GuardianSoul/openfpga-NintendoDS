/* dmarules.nds, ARM9: which DMA goes when, as busorder and dsunits measured it on a DS (ds-rules R433, R432; hbdma_idle). Every DMA copies
   its CPU's timer 0 into memory, so a word is the cycle of its read; the VBlanks are 560,190 cycles apart, so a DMA alone gives the clock
   of all the others. Two stamps in a value, system cycles after the VBlank DMA alone (the DS's own first read: 20 after the line begins). */
#include "../common/con.h"
#include "../common/results.h"
#include "../common/ipc.h"

#define FRAME 560190u
#define TM    0x04000100u
#define ST9   0x02300000u
#define ST7   0x02310000u
#define VR    0x06860000u
#define CTL   (DMA_ENABLE | DMA_32BIT | DMA_SRC_FIX)
#define VBL   (1u << 27)
#define HBL   (2u << 27 | 1u << 25)
#define ITC   0x01000000u
#define S9(i) R32(ST9 + 4 * (i))
#define S7(i) R32(ST7 + 4 * (i))

static u32 frame;                                                /* the VBlanks since the start */
static void arm9(u32 c, u32 d, u32 ctl) { DMA_SAD(c) = TM; DMA_DAD(c) = d; DMA_CNT(c) = 0; DMA_CNT(c) = CTL | ctl; }
static void a7(u32 on) { static u32 n; n = (n + 2) & 0xE; u32 c = n | on; IPCSYNC = c << 8; while ((IPCSYNC & 0xF) != c) ; }
/* the ARM9 waits in ITCM: its code is in uncached main RAM, where the DMAs must be alone */
__attribute__((noinline)) static void spin(volatile u16 *v, u32 l) { while (*v != l) ; }
static void to(u32 l) { ((void (*)(volatile u16 *, u32))ITC)(&VCOUNT, l); }
static void pass(void) { to(230); frame++; }                     /* over the VBlank the case waits for */
/* a time less the frames that printing let pass (the timer has 16 bits) */
static u32 fr(u32 x) { for (u32 j = 0; j < 5; j++) if (((x - j * FRAME + 100) & 0xFFFF) < 5000) return x - j * FRAME; return x; }
static u32 pair(u32 a, u32 b) { a = fr(a); b = fr(b); return (a & 0xFFFF) << 16 | (b & 0xFFFF); }

int main(void)
{
    con_init();
    for (u32 i = 0; i < 16; i++) R32(ITC + 4 * i) = R32((u32)spin + 4 * i);
    VRAMCNT(3) = 0x80;                                           /* bank D: LCDC */
    res_begin("DMARULES", 22);
    a7_wait_ready();
    TM_CNT_L(0) = 0; TM_CNT_H(0) = TM_ENABLE;
    u32 b9, b7, r = 0;
    to(100); a7(0); arm9(0, ST9, VBL | 16); pass(); b9 = S9(0);
    to(100); a7(1); pass(); b7 = S7(0) - FRAME;                  /* (both bases: the first case's VBlank) */
    for (u32 p = 0; p < 2; p++)                                  /* both CPUs at one VBlank, EXMEMCNT bit 15 = p */
    {
        to(100); R16(0x04000204) = (u16)((R16(0x04000204) & 0x7FFF) | p << 15);
        a7(1); arm9(0, ST9, VBL | 16); pass();
        u32 o9 = b9 + (frame - 1) * FRAME, o7 = b7 + (frame - 1) * FRAME;
        res_record(r++, p ? "B1 9 0 15" : "B0 9 0 15", pair(S9(0) - o9, S9(15) - o9), 1);
        res_record(r++, p ? "B1 7 0 1" : "B0 7 0 1", pair(S7(0) - o7, S7(1) - o7), 1);
        res_record(r++, p ? "B1 7 2 15" : "B0 7 2 15", pair(S7(2) - o7, S7(15) - o7), 1);
    }
    R16(0x04000204) = (u16)(R16(0x04000204) | 0x8000);
    to(100); a7(0); for (u32 c = 4; c-- > 0;) arm9(c, ST9 + 16 * c, VBL | 4);
    pass();
    { u32 o = b9 + (frame - 1) * FRAME; for (u32 c = 0; c < 4; c++) { res_record(r++, "CH 0 1", pair(S9(4 * c) - o, S9(4 * c + 1) - o), 1); res_record(r++, "CH 2 3", pair(S9(4 * c + 2) - o, S9(4 * c + 3) - o), 1); } }
    /* an HBlank DMA of one word a line: its cycle in the line, the least and the most over lines 0 to 191, by target */
    for (u32 k = 0; k < 3; k++)
    {
        to(230);
        if (k == 2) arm9(0, VR + 0x1000, HBL | 1);               /* 2: channel 0 into VRAM before channel 1 into main RAM: in that order */
        arm9(1, k == 1 ? VR : ST9 + 0x1000, HBL | 1);
        to(191); to(194); DMA_CNT(0) = 0; DMA_CNT(1) = 0; frame++;
        u32 lo[2] = { 9999, 9999 }, hi[2] = { 0, 0 }, o = b9 + (frame - 2) * FRAME;
        for (u32 q = 0; q < (k == 2 ? 2 : 1); q++)
            for (u32 y = 0; y < 192; y++)
            {
                u32 s = R32((q ? VR + 0x1000 : k == 1 ? VR : ST9 + 0x1000) + 4 * y);
                u32 x = fr(s - o - (y + 71) * 2130 + 20) & 0xFFFF;
                if (x < lo[q]) lo[q] = x; if (x > hi[q]) hi[q] = x;
            }
        res_record(r++, k == 0 ? "HB MAIN" : k == 1 ? "HB VRAM" : "HB CH1", pair(lo[0], hi[0]), lo[0] > 1500 && hi[0] < 4300);
        if (k == 2) res_record(r++, "HB CH0", pair(lo[1], hi[1]), lo[1] <= lo[0]);
    }
    while (r < 22) res_record(r++, "-", 0, 1);
    res_finish();
    for (;;) ;
}
