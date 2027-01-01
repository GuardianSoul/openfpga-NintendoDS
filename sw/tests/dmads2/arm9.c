/* dmads2.nds: the DMA parts of dstrip2.nds (the second DS trip, 2026-12-31: sw/hwref/dstrip2 dma.c and run.itcm.c, the timed code word for word) as a
   test ROM for the whole core: fewer tries, no card. Every row goes out as pairs of stores, a tag to OUT and a value to OUT + 16
   (sim/pocket_ds/dmads2.py reads them from +wwatch and compares them with the DS's files). Tags: 1 dir, 2 cnt, 3 route. */
#include "../common/con.h"
#include "../common/results.h"
#include "../common/ipc.h"

typedef s32 i32;
#define OUT 0x023E0000u
#define VD  0x06860000u
#define SA  0x02300000u                                          /* the source, 256 words */
#define SB  0x02301000u                                          /* the target in main RAM, and the stamps at + 0x400 */
#define U32 (1u << 26)
#define DEC 1u
#define FIX 2u
#define LINE_CYC 2130u
#define SLED 640
#define TMR0 (*(volatile u16 *)0x04000100)
#define TMR1 (*(volatile u16 *)0x04000104)
#define VCNT (*(volatile u16 *)0x04000006)
#define DMA(ch) ((volatile u32 *)(0x040000B0 + 12 * (ch)))
#define ITC __attribute__((section(".text.itc"), noinline))
#define INL static inline __attribute__((always_inline))
typedef struct { u32 ok; i32 a, b; u32 len, cnt; } Hb;

static void out(u32 tag, u32 v) { R32(OUT) = tag; (void)R32(OUT + 0x20); R32(OUT + 16) = v; (void)R32(OUT + 0x20); }
static u32 word(u32 i) { return 0x5A000000u | i * 0x00010001u; }

INL u32 now32(void) { u16 h = TMR1, l = TMR0, h2 = TMR1; if (h != h2) { l = TMR0; h = h2; } return (u32)h << 16 | l; }
/* ---- the timed code, copied to ITCM; the first function marks the copy's start */
ITC u32 t_dma(u32 ch, u32 sad, u32 dad, u32 cnt)
{
    volatile u32 *d = DMA(ch);
    d[2] = 0; d[0] = sad; d[1] = dad;
    u32 i = 0, t0 = now32();
    d[2] = cnt | 1u << 31;
    while ((d[2] >> 31) && ++i < 100000) {}
    u32 t = now32() - t0;
    if (i >= 100000) { d[2] = 0; t = ~0u; }
    return t;
}
INL u32 line_start(i32 line, u16 *tm0)
{
    u16 best = 0;
    for (i32 k = 0; k < 8; k++)
    {
        i32 l = line - 8 + k, prev;
        if (l < 0) l += 263;
        prev = l ? l - 1 : 262;
        u32 i = 0;
        while (VCNT != prev) if (++i > 4000000) return 0;
        i = 0;
        while (VCNT == prev) if (++i > 100000) return 0;
        u16 t = (u16)(TMR0 + (u32)(8 - k) * LINE_CYC);
        if (!k || (s16)(u16)(t - best) < 0) best = t;
    }
    *tm0 = best;
    return 1;
}
INL u32 until(u16 when) { for (u32 i = 0; (s16)((u16)TMR0 - when) < 0;) if (++i > 20000) return 0; return 1; }
/* base: the last look at the timer before the NOPs (the DS's run: 1500) */
ITC void t_hb(i32 line, u32 sad, u32 dad, u32 cnt, u32 tick, u32 val, u32 base, Hb *r)
{
    volatile u32 *d = DMA(0);
    u16 t0 = 0;
    u32 a, b, c, n;
    d[2] = 0; d[0] = sad; d[1] = dad;
    r->ok = line_start(line, &t0) && until((u16)(t0 + 200));
    if (r->ok)
    {
        u32 at = (u16)(t0 + tick);
        d[2] = 1u << 31 | 2u << 27 | cnt;
        until((u16)(t0 + base));
        u32 l0 = now32();
        __asm__ volatile(
            "ldrh %0, [%4]\n"
            "sub %3, %5, %0\n"
            "mov %3, %3, lsl #17\n"
            "mov %3, %3, asr #16\n"
            "cmp %3, #0\n movlt %3, #0\n"
            "cmp %3, %8\n movgt %3, %8\n"
            "rsb %3, %3, %8\n"
            "add pc, pc, %3, lsl #2\n"
            "mov r0, r0\n"
            ".rept 640\n mov r0, r0\n .endr\n"
            "str %6, [%7, #8]\n"
            "ldrh %1, [%4]\n"
            "ldr %2, [%7, #8]\n"
            : "=&r"(a), "=&r"(b), "=&r"(c), "=&r"(n) : "r"(0x04000100), "r"(at), "r"(val), "r"(d), "r"(SLED) : "memory", "cc");
        r->len = now32() - l0;
        r->a = (s16)(u16)(a - t0); r->b = (s16)(u16)(b - t0); r->cnt = c;
        for (u32 i = 0; (d[2] >> 31) && ++i < 20000;) {}
    }
    d[2] = 0;
}
ITC u32 t_vb(const u32 *r0, const u32 *r1, u16 *t0)
{
    volatile u32 *a = DMA(0), *b = DMA(1);
    a[2] = 0; b[2] = 0;
    a[0] = r0[0]; a[1] = r0[1]; b[0] = r1[0]; b[1] = r1[1];
    u32 ok = line_start(192, t0);
    if (ok)
    {
        b[2] = 1u << 31 | 1u << 27 | r1[2];
        if (r0[2]) a[2] = 1u << 31 | 1u << 27 | r0[2];
        u32 n = LINE_CYC;
        __asm__ volatile("1: subs %0, %0, #1\n bne 1b" : "+r"(n) :: "cc");
        u32 i = 0;
        while (((a[2] | b[2]) >> 31) && ++i < 200000) {}
        ok = i < 200000;
    }
    a[2] = 0; b[2] = 0;
    return ok;
}
ITC void t_end(void) { __asm__ volatile("nop"); }
#define AT(f) ((__typeof__(&f))(0x01000000u + ((u32)&f - (u32)&t_dma)))

static void dir_row(u32 k, u32 s, u32 d, u32 sm, u32 dm)
{
    static const u16 ns[6] = { 1, 2, 4, 16, 64, 256 };
    for (u32 w = 0; w < 2; w++) for (u32 j = 0; j < 6; j++)      /* w 0: 32 bits */
    {
        u32 n = ns[j], z = w ? 2 : 4, sad = s + (sm == DEC ? (n - 1) * z : 0), dad = d + (dm == DEC ? (n - 1) * z : 0), t = ~0u;
        for (u32 r = 0; r < 3; r++)
        {
            while (VCNT < 193 || VCNT > 250) ;
            u32 x = AT(t_dma)(3, sad, dad, (w ? 0 : U32) | sm << 23 | dm << 21 | n);
            if (x < t) t = x;
        }
        u32 bad = 0;
        if (s != 0x04000100) for (u32 i = 0; i < n; i++)
        {
            u32 si = sm == FIX ? 0 : sm == DEC ? n - 1 - i : i, di = dm == FIX ? 0 : dm == DEC ? n - 1 - i : i;
            if (dm == FIX && i != n - 1) continue;
            if (w) bad += R16(d + 2 * di) != R16(s + 2 * si); else bad += R32(d + 4 * di) != R32(s + 4 * si);
        }
        out(1u << 28 | k << 16 | w << 15 | n, t | bad << 24);
    }
}

static void put_word(u32 at, u32 v) { R32(SB + 0x800) = v; AT(t_dma)(3, SB + 0x800, at, U32 | 1); }
static u32 get_word(u32 at) { AT(t_dma)(3, at, SB + 0x810, U32 | 1); return R32(SB + 0x810); }

int main(void)
{
    con_init();
    for (u32 a = (u32)&t_dma, i = 0; a + 4 * i < (u32)&t_end + 16; i++) R32(0x01000000u + 4 * i) = R32(a + 4 * i);
    VRAMCNT(3) = 0x80;                                           /* bank D: LCDC */
    res_begin("DMADS2", 1);
    TM_CNT_H(0) = 0; TM_CNT_H(1) = 0; TM_CNT_L(0) = 0; TM_CNT_L(1) = 0; TM_CNT_H(1) = TM_ENABLE | TM_CASCADE; TM_CNT_H(0) = TM_ENABLE;
    for (u32 i = 0; i < 256; i++) R32(SA + 4 * i) = word(i);

    a7_wait_ready();
    static const u32 to[3] = { VD, 0x05000000, 0x07000000 };
    con_clear(TOP);                                              /* (the palette is overwritten: the screen no longer shows a thing) */
    for (u32 t = 0; t < 3; t++) for (u32 m = 0; m < 3; m++) dir_row(t * 3 + m, SA, to[t], m, 0);
    for (u32 f = 0; f < 2; f++) for (u32 m = 0; m < 3; m++)
    {
        for (u32 i = 0; i < 256; i++) R32(VD + 4 * i) = word(i);
        dir_row(9 + f * 3 + m, f ? 0x04000100 : VD, SB, f ? FIX : 0, m);
    }

    static const u32 ta[3] = { SB, 0x03000000, VD };
    static const u16 tk[12] = { 1580, 1590, 1591, 1592, 1593, 1594, 1595, 1596, 1597, 1604, 1628, 1740 };
    i32 line = 20;
    for (u32 v = 0; v < 2; v++) for (u32 t = 0; t < 3; t++) for (u32 q = 0; q < 12; q++)
    {
        Hb h = { 0, 0, 0, 0, 0 };
        u32 wram = R8(0x04000247), tick = tk[q], cnt = U32 | FIX << 21 | 64;
        if (t == 1) R8(0x04000247) = 0;
        put_word(ta[t], 0xFFFFFFFF);
        line = VCNT + 12;
        if (line > 180) line = 20;
        AT(t_hb)(line, SA, ta[t], cnt, tick, v ? 2u << 27 | cnt : 0, 1500, &h);
        u32 x = get_word(ta[t]);
        if (t == 1) R8(0x04000247) = (u8)wram;
        u32 tag = 2u << 28 | v << 24 | t << 20 | tick;
        out(tag, h.ok ? (u32)h.b : 0xDEAD);
        out(tag | 1u << 16, x);
        out(tag | 2u << 16, h.len);
    }

    static const u8 rt[7][2] = { { 0, 1 }, { 1, 2 }, { 0, 0 }, { 1, 0 }, { 0, 2 }, { 3, 1 }, { 3, 0 } };
    static const u8 ns[5] = { 0, 1, 2, 4, 16 };
    static const u32 sa[4] = { SA, VD, 0, 0x04000104 }, da[4] = { SB, VD + 0x1000, 0x05000000, 0 };
    for (u32 o = 0; o < 2; o++) for (u32 k = 0; k < 7; k++)
    {
        if (o && k != 0 && k != 3) continue;
        for (u32 j = 0; j < 5; j++)
        {
            u32 st = o ? SB + 0x400 : VD + 0x2000, n = ns[j];
            u32 r0[3] = { sa[rt[k][0]], da[rt[k][1]], n ? U32 | (rt[k][0] == 3 ? FIX << 23 : 0) | n : 0 };
            u32 r1[3] = { 0x04000100, st, FIX << 23 | 4 };
            u16 t0 = 0;
            u32 ok = AT(t_vb)(r0, r1, &t0);
            for (u32 i = 0; i < 4; i++) out(3u << 28 | o << 24 | k << 20 | i << 16 | n, ok ? (u16)(R16(st + 2 * i) - t0) : 0xDEAD);
        }
    }
    con_init();
    res_record(0, "RAN", 1, 1);
    res_finish();
    for (;;) ;
}
