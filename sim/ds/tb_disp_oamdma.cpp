// OAM rewritten by an immediate DMA (sim/ds/disp_oamdma.sh; Aliens: Infestation, NDS_MiSTer pull request 12): engine E's 256 OAM words, one every
// 4 clocks, from clock T of line 96 on. The old and the new list show the same full picture of 48 OBJs (32 x 32) from other entries and in another
// color, so a line whose OBJs were read while the list changed has pixels of both, or none. DS (R172): line n + 1's OBJs are evaluated from
// the start of line n, so a list written within line 96 once line 97's OBJs are read shows, whole, from line 98 on. The DS reads OAM live, entry by
// entry: about 128 x 2 + 8 x 32 cycles here, 1,024 clocks. A DMA that starts sooner may show in part on line 97 there, and one that runs over the
// line's end may break line 98: neither is measured, so those cases are printed and not judged
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include "Voam.h"
#include "verilated.h"
typedef uint32_t u32;
static Voam* m;
static int beats = 0, wait_n = 0, hc = -1, vc = -1, vlat = 12;
static int nA[2][192], nB[2][192], nN[2][192]; static long late = 0;
static void tick()
{
    m->clk = 0; m->vr_ack = 0; m->vr_rvalid = 0; m->vr_rdata = 0x1111111111111111ull; m->eval();
    if (beats && !wait_n) { m->vr_rvalid = 1; beats--; }
    else if (wait_n) wait_n--;
    else if (m->vr_req) { m->vr_ack = 1; beats = 4; wait_n = vlat; }
    m->eval();
    if (m->line_start) hc = 1; else if (hc >= 0) hc++;
    vc = m->vcount; late += m->stat_late;
    if (m->px_valid && m->px_line < 192)
    {
        int e = m->px_eng, y = m->px_line; if (m->px_x == 0) nA[e][y] = nB[e][y] = nN[e][y] = 0;
        u32 c = m->px_rgb; (c == 0 ? nN : (c & 0x3F) ? nA : nB)[e][y]++;
    }
    m->clk = 1; m->eval();
}
static void io(int e, int a, u32 d) { m->io_addr = e << 10 | a >> 2; tick(); m->io_req = 1; m->io_we = 1; m->io_be = 15; m->io_wdata = d; tick(); m->io_req = 0; m->io_we = 0; tick(); }
static void po(bool oam, int w, u32 d) { m->pal_we = !oam; m->oam_we = oam; m->po_waddr = w; m->po_wdata = d; m->po_be = 15; tick(); m->pal_we = m->oam_we = 0; }
static void until(int line, int clk) { long n = 0; while (!(vc == line && hc >= clk) && n++ < 3000000) tick(); }
static u32 word(bool b, int w)          // word w of the old or the new list
{
    int n = w / 2; int p = b ? (127 - n) : n; bool on = !(p & 1) && p / 2 < 48; p /= 2;
    if (!on) return w & 1 ? 0 : 2u << 8;
    return w & 1 ? (u32)b << 12 : (u32)(p / 8 * 32) | (u32)(p % 8 * 32) << 16 | 2u << 30;
}
int main(int argc, char** argv)
{
    Verilated::commandArgs(argc, argv);
    m = new Voam; m->rst = 1; m->powcnt1 = 0x0203; m->cap_ready = 1;
    for (int i = 0; i < 8; i++) tick();
    m->rst = 0;
    for (int e = 0; e < 2; e++)
    {
        for (int w = 0; w < 256; w++) po(true, e * 256 + w, word(false, w));
        po(false, e * 256 + 128, 0x001F0000); po(false, e * 256 + 128 + 8, 0x03E00000);
        io(e, 0x00, 0x00011010);
    }
    for (int i = 0; i < 60; i++) tick();
    static const int T[] = {0, 64, 128, 256, 400, 1065, 1600, 2192, 2500, 2800, 3000, 3100, 3200, 3236, 3300, 3400, 3600, 3900, 4200};
    int bad = 0, judged = 0, over = 0;
    for (int e = 0; e < 2; e++) for (int t : T)
    {
        until(210, 100); for (int w = 0; w < 256; w++) po(true, e * 256 + w, word(false, w));
        until(262, 4000); until(96, t);
        for (int w = 0; w < 256; w++) { po(true, e * 256 + w, word(true, w)); tick(); tick(); tick(); }
        int el = vc, ec = hc; until(191, 100); until(200, 0);
        int first = -1, mix = 0, miss = 0; char s[200] = ""; int k = 0;
        for (int y = 0; y < 192; y++)
        {
            bool a = nA[e][y] == 256, b = nB[e][y] == 256;
            if (!a && !b) { mix++; miss += nN[e][y]; if (k < 120) k += sprintf(s + k, " %d(%d lost)", y, nN[e][y]); }
            if (b && first < 0) first = y;
        }
        bool in = el == 96 && t >= 1065, ok = first == 98 && !mix;
        printf("engine %c, clock %4d to %d:%4d: new list from line %3d, broken lines %d%s%s\n", "AB"[e], t, el, ec, first, mix, s, ok ? "" : in ? "   NOT AS THE DS" : "   (not judged)");
        judged += in; if (in) bad += !ok; else over += !ok;
    }
    printf("late lines %ld; written after the scan and within the line: %d of %d not as the DS; not judged (sooner, or over the line's end): %d not whole from line 98\n", late, bad, judged, over);
    m->final(); return bad != 0;
}
