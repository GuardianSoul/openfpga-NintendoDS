#!/bin/bash
# timer_test.sh [-DSS_TM0_MUT]: ss7.c's main7() by itself, on modeled registers: after a save the ARM7's four timers go on from the
# counts they had. As in the DS (sys_timers.sv start), a timer takes its count from the reload value only as it is switched on
cd "$(dirname "$0")" || exit 1; t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
python3 - $t <<'P'
import sys
h = open('ss.h').read(); s = open('ss7.c').read()
for n in ('8 ', '16', '32'):
    l = [x for x in h.splitlines() if x.startswith('#define R%s(a)' % n.strip())]; assert len(l) == 1; h = h.replace(l[0], '')
def sub(a, b):
    global s; assert s.count(a) == 1, a; s = s.replace(a, b)
sub('#define S ((struct ss*)0xEE00)', '#define S (&SS)'); sub('*(vu16*)(SH + a)', 'shr(a) & 0xFFFF'); sub('*(vu32*)(SH + a)', 'shr(a)'); sub('*(vu8*)(SH + 0x300)', 'shr(0x300) & 0xFF')
sub('#include "ss.h"', '#include "h.h"\nstatic struct ss SS;')
open(sys.argv[1] + '/h.h', 'w').write(h); open(sys.argv[1] + '/s.h', 'w').write(s)
P
cat > $t/t.cpp <<'C'
#include <stdio.h>
#include <string.h>
typedef unsigned uu;
static unsigned long long now;                      // ARM7 cycles
static struct { uu rel, cnt, ctl; unsigned long long t; } T[4];
static uu steps_busy, sh[0x600];                    // sh: the registers as the game wrote them, by halfwords
static uu shr(uu a) { return sh[a / 2] | sh[a / 2 + 1] << 16; }
static int shift(uu c) { static const int s[4] = { 0, 6, 8, 10 }; return s[c & 3]; }
static uu count(int i)
{
    if (!(T[i].ctl & 0x80) || T[i].ctl & 4) return T[i].cnt;            // (a cascade's lower timer does not overflow in the time of this test)
    unsigned long long n = T[i].cnt + ((now - T[i].t) >> shift(T[i].ctl));
    while (n > 0xFFFF) n -= 0x10000 - T[i].rel;
    return n;
}
static uu rd(uu a)
{
    now += 8; a -= 0x04000000;
    if (a >= 0x100 && a < 0x110) { int i = (a - 0x100) / 4; return a & 2 ? T[i].ctl : count(i) | T[i].ctl << 16; }
    if (a >= 0x400 && a < 0x500 && !(a & 15)) return (T[0].ctl == 0x83 && count(0) >= steps_busy ? 0x7FFFFFFF : ~0u) & shr(a);   // (busy for that many steps of the program's)
    return 0;                                       // SPI, DMA, FIFO: idle. F1C: the ARM9 has let go
}
static void ctl(int i, uu v) { uu c = count(i); if (!(T[i].ctl & 0x80) && v & 0x80) c = T[i].rel; T[i].cnt = c; T[i].t = now; T[i].ctl = v; }
static void wr(uu a, uu v, int n)
{
    now += 8; a -= 0x04000000;
    if (a < 0x100 || a >= 0x110) return;
    int i = (a - 0x100) / 4;
    if (a & 2) ctl(i, v & 0xFFFF); else { T[i].cnt = count(i); T[i].t = now; T[i].rel = v & 0xFFFF; if (n == 4) ctl(i, v >> 16); }
}
template<int N> struct P { uu a; operator uu() const { uu v = rd(a); return N == 4 ? v : v & ((1ull << 8 * N) - 1); } uu operator=(uu v) { wr(a, v, N); return v; } };
#define R8(a)  (P<1>{ (uu)(a) })
#define R16(a) (P<2>{ (uu)(a) })
#define R32(a) (P<4>{ (uu)(a) })
#include "s.h"
static int bad;
static void t(const char* name, const uu (*g)[3], uu playing)          // g: count, reload, control of each timer
{
    memset((void*)&SS, 0, sizeof SS); memset(sh, 0, sizeof sh); memset(T, 0, sizeof T); now = 0;
    for (int i = 0; i < 4; i++) { T[i].cnt = g[i][0]; T[i].rel = sh[0x80 + 2 * i] = g[i][1]; T[i].ctl = sh[0x81 + 2 * i] = g[i][2]; }
    // channel 4: a PCM16 loop of 4,000 words at its place when `playing`
    if (playing) { sh[0x440 / 2 + 1] = 0xA840; sh[0x44C / 2] = 4000; sh[0x448 / 2] = 0xF000; SS.snd[4] = 0xA8400000; }
    steps_busy = playing; sh[0x500 / 2] = 0x807F;
    SS.go = GO_SAVE; SS.at9 = 3;
    main7();
    if (playing && !SS.pos[4]) { bad++; printf("FAIL: %s: no place measured, the test shows nothing\n", name); }
    for (int i = 0; i < 4; i++)
    {
        uu c = count(i), d = (c - SS.c7.tmr[i]) & 0xFFFF, w = g[i][0];
        if (T[i].ctl != g[i][2] || T[i].rel != g[i][1]) { bad++; printf("FAIL: %s: timer %d control %04X reload %04X, not %04X %04X\n", name, i, T[i].ctl, T[i].rel, g[i][2], g[i][1]); }
        if (!i && !(g[i][2] & 0x80)) continue;      // (switched off: a DS has no way to write a count back. The program used timer 0; the game's next start loads it)
        if (((SS.c7.tmr[i] - w) & 0xFFFF) > 64 || d > (g[i][2] & 0x80 ? 2048 : 0)) { bad++; printf("FAIL: %s: timer %d goes on from %04X, not %04X\n", name, i, c, w); }
    }
}
int main(void)
{
    static const uu kh[4][3] = { { 0xB77D, 0, 0xC1 }, { 0x3E7B, 0, 0xC1 }, { 0, 0, 0 }, { 0x1000, 0xF280, 0 } };
    static const uu off[4][3] = { { 0x1234, 0x4000, 0 }, { 0x2222, 0, 0x83 }, { 0x3333, 0, 0x84 }, { 0x8000, 0xF280, 0xC2 } };
    t("no sound", kh, 0); t("a channel plays", kh, 300); t("timer 0 off", off, 0); t("timer 0 off, a channel plays", off, 300);
    puts(bad ? "timers: FAIL" : "timers: PASS"); return bad != 0;
}
C
g++ -O1 -w -fpermissive "$@" -I$t $t/t.cpp -o $t/t && timeout 20 $t/t
