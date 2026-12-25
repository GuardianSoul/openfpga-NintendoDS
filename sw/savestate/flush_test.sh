#!/bin/bash
# flush_test.sh [old|one|half]: ss9.c's page() with its put, get, check, pack and unpack, run on the PC over a model of the VRAM port
# (rtl/ds/nds_vram.sv): the read lines it holds do not know the state buffer's page, and a posted write goes to the page that is on when it
# leaves. A state whose packed blocks are read from the very offsets of the VRAM block being written, at every word of a line and in both
# lines, saved and loaded with one line, two lines by turns and two by address bit 5 (VR_PFS), written lines emptied or updated (VR_RUP).
# old, one, half: planted bugs, each must FAIL (old: the two reads up to NDSPlay080, one line only with VR_PFS). `all`: everything
cd "$(dirname "$0")" || exit 1
if [ "$1" = all ]; then
    bash "$0" || exit 1
    for m in old one half; do bash "$0" $m 2>&1 | grep -q '^flush: FAIL:.*saves' || { echo "flush: FAIL: planted bug '$m' not caught"; exit 1; }; echo "flush: planted bug '$m' caught"; done
    exit 0
fi
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
python3 - "$1" > $t/q.h <<'P' || exit 1
import re, sys
s = open('ss9.c').read(); s = s[s.index("// ---- the state's buffer"):s.index('// the same with the stack')]
def r(x, y):
    global s
    assert s.count(x) == 1, (s.count(x), x); s = s.replace(x, y)
r('__asm__("mov %0, #0" : "=r"(p)); return p;', 'p = ITCM; return p;')
r('const u32 *s = (const u32*)(LCDC', 'const vu32 *s = (const vu32*)(LCDC')
f = '        (void)R32(LCDC + 0xA3F00 + 0xC0 * k); (void)R32(LCDC + 0xA3F20 + 0xC0 * k);\n'
m = sys.argv[1]
if m == 'old': r(f, '        (void)R32(LCDC + 0xA3F00); (void)R32(LCDC + 0xA3FC0);\n')
if m == 'one': r(f, '        (void)R32(LCDC + 0xA3F00); (void)R32(LCDC + 0xA3FE0);\n')
if m == 'half': r(f, '        if (!k) { (void)R32(LCDC + 0xA3F00); (void)R32(LCDC + 0xA3F20); }\n')
print(s)
P
cat > $t/t.cpp <<'C'
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <sys/mman.h>
typedef unsigned char u8; typedef unsigned short u16; typedef unsigned int u32; typedef unsigned long uptr;
enum : u32 { LCDC = 0x06800000, CTL = 0x04000F1C, DTCM = 0x0B000000, MAIN = 0x02000000, SRAM = 0x03800000, OFF_ITCM = 0x800, OFF_STREAM = 0xC800, BUF = 0x400000 };
enum { C_RUN = 1, C_MODE = 8 };
// ---- the VRAM port
static u32 vram[0x40000], buf[8][0x20000], pg, pfs, rup, two;
static struct { u32 on, tag, w[8], page; } ln[2]; static u32 cur;
static struct { u32 a, d; } q[1 << 20]; static u32 qn; static u32 meet[2];
static u32 stream_at();
static u32* at(u32 o) { return pg ? &buf[pg - 8][(o & 0x7FFFF) / 4] : &vram[o / 4]; }
static void drain() { for (u32 i = 0; i < qn; i++) *at(q[i].a) = q[i].d; qn = 0; }
static u32 rd(u32 o)
{
    for (int i = 0; i < 2; i++) if (ln[i].on && ln[i].tag == o >> 5) { cur = i; return ln[i].w[o >> 2 & 7]; }
    drain();                                            // (a read from the SDRAM takes longer than the few posted words)
    int f = !two ? 0 : pfs ? o >> 5 & 1 : !cur; cur = f;
    ln[f].on = 1; ln[f].tag = o >> 5; ln[f].page = pg; for (u32 i = 0; i < 8; i++) ln[f].w[i] = *at((o & ~31u) + 4 * i);
    return ln[f].w[o >> 2 & 7];
}
static void wr(u32 o, u32 d)
{
    u32 p = stream_at(); if (!pg && (p & 31) && (p & 0x7FFFF) >> 5 == o >> 5) meet[o >> 5 & 1]++;
    if (qn == 1 << 20) drain();
    q[qn].a = o; q[qn++].d = d;
    for (int i = 0; i < 2; i++) if (ln[i].on && ln[i].tag == o >> 5) { if (rup) ln[i].w[o >> 2 & 7] = d; else ln[i].on = 0; }
}
struct vu32
{
    u32 v;
    u32 g() const { u32 a = (u32)(uptr)this; return a - LCDC < 0x100000 ? rd(a - LCDC) : v; }
    operator u32() const { return g(); }
    u32 operator=(u32 d) { u32 a = (u32)(uptr)this; if (a - LCDC < 0x100000) wr(a - LCDC, d); else v = d; return d; }
    u32 operator=(const vu32& o) { return *this = o.g(); }
};
struct ctl { void operator=(u32 d) { pg = d >> 4 & 15; } };
#define R32(a) (((const vu32*)(uptr)(a))->g())
#define R8(a) (*(ctl*)(uptr)(a))
static u32 *ITCM, *BLK_, *HASH_;
#define BLOCK ((u8*)BLK_)
#define HASH ((u16*)HASH_)
#define LZFN static __attribute__((noinline))
static struct { vu32 x[8]; } rec, *const S = &rec;       // (check() keeps the checksum after each 512 KiB)
#include "lz.h"
#include "q.h"
static u32 loading;
static u32 stream_at() { return loading ? pos : 0; }
// ---- a save and a load, as main9's
static u32* map(u32 a, u32 n) { void* p = mmap((void*)(uptr)a, n, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED_NOREPLACE, -1, 0); if (p != (void*)(uptr)a) { puts("flush: FAIL: no memory at the DS's addresses"); exit(1); } return (u32*)p; }
static u32 sd; static u32 rnd() { sd ^= sd << 13; sd ^= sd >> 17; sd ^= sd << 5; return sd; }
enum { MB = 21 * BLK, SB = 0x18000, KB = 0x4000, VB = 0xA4000 };         // (21 blocks: the VRAM's part of the stream starts 0x3790 under a page's end)
static u32 m0[MB / 4], s0[(SB + 0x8000 + KB) / 4], v0[VB / 4], i0[0x2000], d0[0x1000], l0[BLK / 4];
static int bad;
static void left(const char* w) { for (int i = 0; i < 2; i++) if (ln[i].on && ln[i].page) { printf("FAIL: a line of the buffer (%05X) is held behind the %s\n", ln[i].tag << 5, w); bad++; } if (qn) drain(); }
static void one(u32 seed, u32 easy)
{
    u32 *mn = (u32*)(uptr)MAIN, *sr = (u32*)(uptr)SRAM, *dt = (u32*)(uptr)DTCM; sd = seed * 2654435761u | 1;
    auto fill = [&](u32* p, u32 bytes) { for (u32 b = 0; b < bytes / BLK; b++) { u32 k = easy ? rnd() % 4 : 0, x = rnd(); for (u32 i = 0; i < BLK / 4; i++) p[b * BLK / 4 + i] = k == 1 ? 0 : k == 2 ? x : k == 3 && i & 3 ? i : rnd(); } };
    fill(m0, MB); fill(s0, sizeof s0); fill(v0, VB); fill(i0, 0x8000); fill(d0, 0x4000); fill(l0, BLK);
    memcpy(mn, m0, MB); memcpy(sr, s0, sizeof s0); memcpy(vram, v0, VB); memcpy(ITCM, i0, 0x8000); memcpy(dt, d0, 0x4000); memset(buf, 0, sizeof buf);
    ln[0].on = ln[1].on = pg = qn = loading = 0; int b0 = bad;
    pos = OFF_ITCM; sum = 0; room = 1; put(itcm(), 0x2000); put(dt, 0x1000); pos = OFF_STREAM;
    pack(MAIN, MB); pack(SRAM, SB); pack(SRAM + 0x20000, KB); pack(LCDC, VB); u32 h = BLK; put(&h, 1); put(l0, BLK / 4); for (h = 0; pos & 31;) put(&h, 1);
    u32 end = pos, x = sum; pos = OFF_ITCM; get(itcm(), 0x2000); get(dt, 0x1000); left("save");
    if (memcmp(vram, v0, VB)) { puts("FAIL: the save wrote into VRAM"); bad++; }
    memset(mn, 0x55, MB); memset(sr, 0x55, sizeof s0); memset(vram, 0x55, VB); memset(ITCM, 0x55, 0x8000); memset(dt, 0x55, 0x4000);
    if (check(end) != x) { puts("FAIL: the checksum"); bad++; }
    loading = 1; pos = OFF_STREAM;
    if (unpack(MAIN, MB) || unpack(SRAM, SB) || unpack(SRAM + 0x20000, KB) || unpack(LCDC, VB)) { printf("FAIL: unpacking stops at %X\n", pos); bad++; }
    else
    {
        static u32 l1[BLK / 4]; get(&h, 1); get(l1, BLK / 4); loading = 0; pos = OFF_ITCM; get(itcm(), 0x2000); get(dt, 0x1000); left("load");
        if (memcmp(l1, l0, BLK) || h != BLK || memcmp(mn, m0, MB) || memcmp(sr, s0, SB) || memcmp(sr + 0x8000, s0 + 0x8000, KB) || memcmp(vram, v0, VB) || memcmp(ITCM, i0, 0x8000) || memcmp(dt, d0, 0x4000))
            { puts("FAIL: a memory is not as it was saved"); bad++; }
    }
    if (bad != b0) printf("  (seed %u, %s, VR_PFS %u, VR_RUP %u)\n", seed, two ? "two lines" : "one line", pfs, rup);
}
int main()
{
    map(MAIN, MB); map(SRAM, 0x28000); map(DTCM, 0x4000); ITCM = map(0x10000000, 0x8000); BLK_ = map(0x10010000, 0x8000); HASH_ = map(0x10020000, 0x4000);
    u32 n = 0; for (u32 c = 0; c < 6; c++) for (u32 e = 0; e < 5; e++, n++) { two = c > 1; pfs = c > 3; rup = c & 1; one(e + 1, e > 1); }
    if (meet[0] < 100 || meet[1] < 100) { printf("FAIL: the state does not meet the case: %u, %u\n", meet[0], meet[1]); bad++; }
    printf("flush: %s: %u saves and loads; written over the line being read %u times in the even and %u in the odd lines\n", bad ? "FAIL" : "PASS", n, meet[0], meet[1]); return bad != 0;
}
C
g++ -O1 -w -fno-strict-aliasing -fno-delete-null-pointer-checks -I$t -I. $t/t.cpp -o $t/t && $t/t
