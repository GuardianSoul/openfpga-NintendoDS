/* ssgx.nds: a game that spreads one 3D command over frames, for the save states (sw/savestate/ss9.c quiet, gx_clear).
   The first three rounds (for the save) take four VBlanks: at three of them the ARM9 spins with part of an MTX_LOAD_4x4 sent (GXSTAT reads
   idle, no polygon yet), at the fourth it stands in a wait for interrupt with the round's picture swapped. The later ones (for the load) have
   no such wait and no picture: every VBlank falls inside a command. The matrix goes through its own port, in round 1 as a packed word with
   a POLYGON_ATTR behind it. After it the clip matrix must be the round's; a state taken inside the command,
   or loaded over one without ending it, leaves another. Build with -DNOWAIT: the fourth VBlank is spun for, too.
   sim/pocket_ds/ssgx.sh saves and loads it. */
#include "../common/con.h"
#include "../common/results.h"
#include "../common/ipc.h"

#ifndef ROUNDS
#define ROUNDS 9u
#endif
#define GX(c) R32(0x04000400 + 4 * (c))
#define GXSTAT R32(0x04000600)
static const u8 part[4] = { 5, 4, 4, 3 };
static u32 m[16];

static u32 idle(void) { for (u32 i = 0; i < 200000; i++) if (!(GXSTAT & 0x09FF0000)) return 1; return 0; }
static void spin_vblank(void) { while (VCOUNT >= 192) ; while (VCOUNT < 192) ; while (VCOUNT < 200) ; }
static void vblank(void)
{
#ifdef NOWAIT
    spin_vblank();
#else
    IF = IRQ_VBLANK;
    while (!(IF & IRQ_VBLANK)) __asm__ volatile("mcr p15, 0, %0, c7, c0, 4" :: "r"(0));
    while (VCOUNT < 200) ;
#endif
}
static void round_matrix(u32 r)
{
    for (u32 i = 0; i < 16; i++) m[i] = i % 5 == 0 ? 0x1000 : 0;
    m[0] = 0x0800 + 0x40 * r; m[5] = 0x0900 + 0x20 * r; m[4] = 0x10 * r + 3; m[8] = 0x123 + r; m[12] = 0x100 * r; m[13] = 0x21 * r + 1;
}

int main(void)
{
    con_init();
    res_begin("SSGX", 5);
    RESULT->magic = 0;
    int up = a7_wait_ready();
    POWCNT1 = 0x820F;
    DISPCNT_A = 0x00010108;                                      /* BG0 = 3D */
    R16(0x04000060) = 0;
    R32(0x04000350) = 0x001F0000 | 0x3C00; R16(0x04000354) = 0x7FFF;
    GXSTAT = 0x8000;
    DISPSTAT = 8; IE = IRQ_VBLANK; IME = 1;
    __asm__ volatile("msr cpsr_c, #0x9F");                       /* FIQ on, IRQ off: a wait for interrupt just ends */
    for (u32 i = 0; i < 10; i++) vblank();
    GX(0x60) = 0xBFFF0000;
    GX(0x10) = 0; GX(0x15) = 0; GX(0x10) = 1; GX(0x15) = 0;
    GX(0x50) = 0; vblank();
    RESULT->magic = RESULT_MAGIC;                                /* the bench may ask now */
    u32 bad = 0, first = ~0u, late = 0, got = 0;
    for (u32 r = 0; r < ROUNDS; r++)
    {
        volatile u32* p = &GX(r == 1 ? 0x00 : 0x16);
        round_matrix(r);
        if (r == 1) *p = 0x2916;
        for (u32 k = 0, i = 0; k < 4; k++)
        {
            for (u32 e = i + part[k]; i < e; i++) *p = m[i];
            if (k < 3) spin_vblank();
        }
        if (r == 1) *p = 0x001F00C0; else GX(0x29) = 0x001F00C0;
        if (!idle()) late++;
        u32 d = 0;
        for (u32 i = 0; i < 16; i++) { u32 v = R32(0x04000640 + 4 * i); if (v != m[i]) { if (!bad && !d) got = v; d++; } }
        if (d) { if (!bad) first = r; bad++; }
        if (r >= 3) continue;
        GX(0x40) = 0; GX(0x20) = 0x1F | 0x3E0 * (r == 1) | r << 10;
        GX(0x23) = 0x08000800; GX(0x23) = 0; GX(0x23) = 0xF8000800; GX(0x23) = 0; GX(0x23) = 0x0800F800; GX(0x23) = 0;
        GX(0x41) = 0; GX(0x50) = 0;
        vblank();
    }
    if (up) up = 1;
    res_check(0, "A7 UP", up, 1);
    res_check(1, "BAD ROUNDS", bad, 0);
    res_check(2, "NOT IDLE", late, 0);
    res_record(3, "FIRST BAD", first, bad == 0);
    res_record(4, "ITS WORD", got, bad == 0);
    res_finish();
    for (;;) ;
}
