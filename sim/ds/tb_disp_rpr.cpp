// nds_disp RPR against the DS (sim/ds/disp_rpr.sh ds): BG2X written D ticks into a line. On the DS the first line it shows on has exactly the
// written value, the one after it PB more (dsunits 2026-12-22: ds-rules R171). The state words nds_disp hands the 2D engine at each line's HBlank
// (tb_disp_rpr late: WYR, a line whose registers load around the next line's start, below.) are read (word 7: BG2X), for both engines, a whole word and a halfword each time (only the whole word is measured: a halfword joining the halfword
// written last, and the result showing exactly, is GBATEK's rule). The line it shows on is printed: RPR leaves it as it is
#include <cstdio>
#include <cstdint>
#include <cstring>
#include "Vrpr.h"
#include "verilated.h"
typedef uint32_t u32;
static Vrpr* m;
static int beats = 0, wait_n = 0;            // one VRAM block in flight, all zeros
static int hc = -1, vc = -1;
static u32 w[2][263][22];
static bool hold = false, fresh = false;      // late: no VRAM answer; every block read again
static long now = 0, start_at = 0, pre_at = 0, w16_at[2] = {0, 0};   // clocks: the last line start, Q_PRE's start, state word 16's load
static u32 w13[2] = {0, 0}, l13[2][256];
static u32 w16[2] = {0, 0}, l16[2][256]; static long lpre[256], l16_at[2][256], lstart[263];
static int qd = 0, go_d = 0;
static void tick()
{
    m->clk = 0; m->vr_ack = 0; m->vr_rvalid = 0; m->vram_wr = fresh && hc == 3100; m->eval();
    if (hold) ;
    else if (beats && !wait_n) { m->vr_rvalid = 1; beats--; }
    else if (wait_n) wait_n--;
    else if (m->vr_req) { m->vr_ack = 1; beats = 4; wait_n = 12; }
    m->eval();
    if (m->line_start) hc = 1; else if (hc >= 0) hc++;
    vc = m->vcount;
    if (m->st_we && vc >= 0 && vc < 263) w[m->st_eng][vc][m->st_addr] = m->st_data & (m->st_addr == 7 ? 0x0FFFFFFFu : ~0u);
    // the words of the line that is started next: engine A's job names it a clock after l3d_go
    now++;
    if (m->line_start) { start_at = now; lstart[vc] = now; }
    int q = m->q_state & 7; if (q == 2 && qd != 2) pre_at = now; qd = q;
    if (m->st_we && m->st_addr == 13) w13[m->st_eng] = m->st_data;
    if (m->st_we && m->st_addr == 16) { w16[m->st_eng] = m->st_data; w16_at[m->st_eng] = now; }
    if (go_d) { int l = m->l3d_line; lpre[l] = pre_at; for (int e = 0; e < 2; e++) { l13[e][l] = w13[e]; l16[e][l] = w16[e]; l16_at[e][l] = w16_at[e]; } }
    go_d = m->l3d_go;
    m->clk = 1; m->eval();
}
static void io(int e, int a, u32 d, int be = 15)
{
    m->io_addr = e << 10 | a >> 2; m->io_we = 1; m->io_be = be; m->io_wdata = d; tick();
    m->io_req = 1; tick();
    m->io_req = 0; m->io_we = 0; tick();
}
static void until(int line, int clk) { long n = 0; while (!(vc == line && hc >= clk) && n++ < 1500000) tick(); }
int main(int argc, char** argv)
{
    Verilated::commandArgs(argc, argv);
    m = new Vrpr;
    m->rst = 1; m->powcnt1 = 0x0203; m->cap_ready = 1; m->vr_ack = 0;
    for (int i = 0; i < 8; i++) tick();
    m->rst = 0;
    for (int i = 0; i < 100; i++) tick();
    int bad = 0, L = 8;
    // edge: WIN0H is written T clocks after line L's HBlank, X1 > X2 before and not after it, or the other way round. A line leaves its window 0 open
    // for the next one (word 16 bit 9) if X1 > X2 in the edges it was drawn with (its word 13); WIN0V has all lines
    if (argc > 1 && !strcmp(argv[1], "edge")) {
        int n = 0, wr = 0, nl = 0;
        for (int T = 0; T < 4260; T += 30)
            for (int k = 0; k < 2; k++) {
                if (L > 176) { until(200, 100); L = 8; }
                until(L - 2, 100);
                for (int e = 0; e < 2; e++) { io(e, 0x00, 0x00012402); io(e, 0x44, 192); io(e, 0x40, k ? 0x0A64 : 0xC832); }
                int h = 3216 + 4 + T;
                until(h < 4256 ? L : L + 1, h < 4256 ? h : h - 4256);
                io(0, 0x40, k ? 0xC832 : 0x0A64); io(1, 0x40, k ? 0xC832 : 0x0A64);
                until(L + 4, 3000);
                for (int e = 0; e < 2; e++) for (int l = L; l < L + 3; l++) {
                    bool x = (l13[e][l] & 0xFF) > (l13[e][l] >> 8 & 0xFF);
                    n++; if ((l16[e][l + 1] >> 9 & 1) != x) { wr++; }
                    nl += l == L && (l13[e][l] & 0xFF) == (k ? 0x0Au : 0xC8u);        // (written after the line was taken)
                }
                L += 6;
            }
        printf("edge: %d lines behind a write at 142 times of a line, both ways, both engines (%d writes after the line was taken): %d not by the line's own edges\n", n, nl, wr);
        bad = wr != 0 || nl < 100;
        printf(bad ? "FAIL\n" : "PASS\n");
        return bad;
    }
    // late: line L-1's jobs get no VRAM answer until clock T of line L, so L's registers are taken around the start of L+1, where window 0 opens
    // (WIN0V's Y1 = L+1). Word 16 bit 8, the window's state, must be 0 for L and 1 for L+1. In a line whose setup (Q_PRE) began before L+1's start but
    // whose word 16 loads after it, the registers without WYR already have L+1's state. (A line taken wholly after the next one's start has it either way)
    if (argc > 1 && !strcmp(argv[1], "late")) {
        int n[3] = {0, 0, 0}, wr[3] = {0, 0, 0}, wn = 0, first = -1;
        fresh = true;
        for (int pass = 0; pass < 2; pass++)
            for (int T = pass ? first - 160 : 1200; T < (pass ? first + 160 : 4240); T += pass ? 2 : 64) {
                if (L > 176) { until(200, 100); L = 8; }
                until(L - 3, 100);
                for (int e = 0; e < 2; e++) {
                    io(e, 0x00, 0x00012402); io(e, 0x20, 0x00100100); io(e, 0x24, 0x01000000); io(e, 0x28, 0); io(e, 0x2C, 0);
                    io(e, 0x40, 0x1020); io(e, 0x44, (L + 1) << 8 | (L + 3));
                }
                until(L - 1, 3200); hold = true; until(L, T); hold = false;
                until(L + 2, 3000);
                long s = lstart[L + 1];
                if (!pass) { if (first < 0 && l16_at[1][L] > s) first = T; L += 8; if (first >= 0) break; continue; }
                for (int e = 0; e < 2; e++) {
                    int k = l16_at[e][L] <= s ? 0 : lpre[L] <= s ? 1 : 2;         // before the start, around it, after it
                    n[k]++; wr[k] += (l16[e][L] >> 8 & 1) != 0; wn += (l16[e][L + 1] >> 8 & 1) != 1;
                }
                L += 8;
            }
        printf("late: word 16 loaded before the next line's start: %d cases, %d wrong; setup before it, word 16 after it: %d, %d wrong; all after it: %d, %d wrong; "
               "the next line: %d wrong\n", n[0], wr[0], n[1], wr[1], n[2], wr[2], wn);
        bad = wr[0] || wr[1] || wn || n[0] < 10 || n[1] < 10 || n[2] < 10;
        printf(bad ? "FAIL\n" : "PASS\n");
        return bad;
    }
    static const int ds[] = {50, 800, 1500, 1590, 1606, 1612, 1616, 1620, 1624, 1640, 1700, 1800, 2000, 2060, 2110};
    for (int d : ds)
        for (int k = 0; k < 4; k++) {
            int e = k & 1, half = k >> 1;
            if (L > 180) { until(200, 100); L = 8; }
            until(L - 4, 100);
            io(e, 0x00, 0x00010402); io(e, 0x20, 0x00100100); io(e, 0x24, 0x01000000);   // mode 2, BG2; PA PB, PC PD
            io(e, 0x28, 0x40000); io(e, 0x2C, 0);                                       // (the low half at the DS's reset value: 0)
            until(L, 2 * d - 4);
            if (half) io(e, 0x28, 0x2340, 3); else io(e, 0x28, 0x52340);
            u32 want = half ? 0x42340 : 0x52340;
            until(L + 3, 4000);
            int fx = -9;
            for (int l = L - 1; l <= L + 3; l++) if (fx < 0 && (w[e][l][7] & 0xF000) == 0x2000) fx = l;
            u32 v0 = fx < 0 ? 0 : w[e][fx][7], v1 = fx < 0 || fx >= L + 3 ? 0 : w[e][fx + 1][7];
            bool ok = v0 == want && v1 == want + 0x10;
            if (!ok) bad++;
            printf("%s engine %c, %s written %4d ticks into line n: from n%+d, %05x then %05x; %s %05x then %05x\n",
                   ok ? "ok " : "BAD", "AB"[e], half ? "BG2X_L" : "BG2X  ", d, fx - L, v0, v1, half ? "GBATEK" : "DS", want, want + 0x10);
            L += 8;
        }
    printf(bad ? "FAIL: %d of 60 not as the DS / GBATEK\n" : "PASS: %d of 60 not as the DS / GBATEK\n", bad);
    return bad != 0;
}
