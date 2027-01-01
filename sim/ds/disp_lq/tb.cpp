// The 2D line queue (nds_disp LQ, docs/results/line-queue-20261231) against nds_disp without it (run.sh). Every picture has random register writes in every
// line, a random 3D layer with its scroll, display capture, and an HBlank DMA that writes the palettes, OAM or VRAM; some have Fill Screen's 230 lines, some
// are skipped (Fast Forward). All of it depends on the raster's place alone, or on the number of the DMA's pulse, so a file with a hash of every line and
// engine must be the same with the queue on a slow VRAM as without it on a fast one. key=value:
//   lat, stall, every, at    clocks of a VRAM block; more of them, once a line, in the lines (number mod every) == at; from=, to= : in these lines alone
//   g3, hold                 clocks a VRAM block waits behind the 3D's reads;  1: not while the queue is behind (lq_bh), as nds_gpu3d TXH has it
//   dw, dc                   the DMA's words a line and clocks a word;  dk: 1 palettes, 2 OAM, 4 VRAM (one kind a picture, in turn)
//   wr, pair                 clocks nds_video takes to copy a line to SDRAM (one more may wait); 1: both engines' lines;  wx: the same for line 3 of every eight
//   d3                       up to this many clocks after its own HBlank a 3D line comes (one in six; they come in their order)
//   x, sk                    1: every third picture has 230 lines; every fourth is skipped
//   lt (LQL), oc, ow (LQO)   2: a write shows as the DS has it; 1: the same picture without LQL or LQO, by a later write. lt: WINxH and BGxX / BGxY at any
//                            clock show from the next line (1: written behind the line's HBlank). oc: the sprites' mapping and MOSAIC's sprite height show
//                            two lines on (1: written a line later). ow: OAM words written by the CPU in the HBlank show two lines on (1: in the next line)
//   wi (LQL)                 one write a picture of a reference point or of WINxH at a clock about the latch's (3), behind that line's HBlank (1) or the next's (2)
//   oe                       1: the sprites' layer goes off and on again every 16 lines, in the HBlank
//   ff                       1: Fast Forward: where all is done the raster jumps to its next event, as nds_ff has it do (every fourth picture is skipped, as ever).
//                            With d3, the 3D lines are drawn one after the other, up to three ahead, each in 300 clocks to that many more
//   fw                       1, with ff: the raster waits at a line's end for its picture to begin, as nds_ff WAIT2D has it do (2: however long it takes)
//   frames, seed, out, mut   mut: mutate.py's planted bug;  v=1: each line that isn't whole when it is shown;  dbg=N: the state words of picture N
#include <cstdio>
#include <cstdlib>
#include <cstdint>
#include <cstring>
#include <string>
#include <map>
#include "Vlq.h"
#include "verilated.h"
typedef uint8_t u8; typedef uint32_t u32; typedef uint64_t u64;
static Vlq* m;
static std::map<std::string, std::string> A;
static long arg(const char* k, long d) { return A.count(k) ? strtol(A[k].c_str(), 0, 0) : d; }
static u32 rs = 1; static u32 rnd() { rs ^= rs << 13; rs ^= rs >> 17; rs ^= rs << 5; return rs; }
static u64 mix(u64 a) { a *= 0x9E3779B97F4A7C15ull; a ^= a >> 29; a *= 0xBF58476D1CE4E5B9ull; return a ^ a >> 32; }
static const int LINE = 4260, HBL = 3216;
static int hc = -1, vc = -1, pic = -1; static u64 now = 0;
static int lat, stall, every, slot_at, l_from, l_to, dw, dc, dk, wr, pair_, d3, lt, oc, ow, ff, fw, g3, hold; static bool lq;
static int oc_ = 0, gn = 1, vl = -1, rl = 0, rt = 0, n3 = 192; static long held = 0;                  // fw: the output's line, nds_ff's gn, the line before, clocks waited. ff with d3: the 3D lines done, clocks to the next
// VRAM: random by address and by the last DMA word written near it
static u32 vgen[1024]; static u32 blk = 0; static int beats = 0, wait_n = 0;
// the pictures: lines -19 to 210 (index + 19)
static u32 px[2][230][256]; static short np[2][230], nsh[230]; static u8 sw[230]; static long exl = 0; static u64 caph; static long ncap;
static long nhold = 0, late = 0, shown = 0, npix = 0, stage_lost = 0, dlost = 0, npulse = 0, hbt[192], dsum = 0, dmax = 0, badpulse = 0, early3 = 0, nog = 0, race = 0, waitbad = 0, npu = 0, ndma = 0;
static int st_l = -1; static long jt = 0, jmax = 0;                                              // the line the last stall was in; a line's jobs, clocks
static int dq = 0, dph = 0, dn = 0, pn = 0, dkind = 0;                                       // the DMA: words left, clocks to the next, pulse number
static int vb = 0; static u32 v_a, v_d;                                                      // its VRAM word waits in nds_vram's buffer
static int cw = 0; static u32 cw_a, cw_d;                                                    // the CPU's palette (1) or OAM (2) word
static int ffn = 0;                                                                          // clocks without anything to do
static int wr_t = 0, wr_l = 0, wx; static bool wr_w = false; static int wrn(int l) { return wx && l % 8 == 3 ? wx : wr; }
static u64 t3[232]; static int need3 = 0; static bool sk = false, xl = false, vb_ = false;
static int first_late = -99, last_late = -99;
static int slotv(int l) { return l >= 237 ? l - 256 + 19 : l + 19; }
static void tick()
{
    m->clk = 0; m->vr_ack = 0; m->vr_rvalid = 0; m->pal_we = m->oam_we = 0; m->vram_wr = 0;
    bool oe = oc_ == LINE - 1, ls = vc != vl; vl = vc; oc_ = oe ? 0 : oc_ + 1;
    if (ls && vc == 192) gn = 1; else if (ls && !oe) gn += gn < 15; else if (!ls && oe) gn -= gn > 0;
    m->ff_hold = fw && m->ff_on && m->ff_late && (gn >= 2 || fw == 2); held += m->ff_hold;
    now++; bool cpu = cw != 0;                                                                // (one master on the bus: a DMA word waits for the CPU's)
    if (cw) { m->pal_we = cw == 1; m->oam_we = cw == 2; m->po_waddr = cw_a; m->po_wdata = cw_d; cw = 0; }
    if (vb && !--vb) { vgen[v_a] = v_d; m->vram_wr = 1; if (m->bg_on || m->obj_on) race++; }
    // the DMA's word
    else if (dq && !vb && !cpu) {
        if (!lq && (m->bg_on || m->obj_on)) ;                                                // (without the queue: once the line's jobs are done, as the DS's order is)
        else if (dph) dph--;
        else {
            u64 h = mix((u64)pic << 40 | (u64)dn << 16 | dq);
            if (dkind == 1) { m->pal_we = 1; m->po_waddr = h % 512; m->po_wdata = (h >> 16) & 0x7FFF7FFF; }
            else if (dkind == 2) { m->oam_we = 1; m->po_waddr = h % 512; m->po_wdata = h >> 9 & 1 ? 0 : (u32)(h >> 20); m->po_wdata = (h % 2) ? (h >> 16) & 0xF3FF : ((h >> 16) & 0xC1FF1CFF & ~0x0200u) | ((h >> 20) & 0x3E000000u); }
            else { v_a = h % 1024; v_d = (u32)(h >> 32); vb = 6 + (h >> 12) % 40; }
            ndma++; dph = dc - 1; dq--;
            if (dkind != 4 && (m->bg_on || m->obj_on)) { race++; if (vb_ && race < 20) printf("picture %d line %d clock %d: a word beside a job (%d %d)\n", pic, vc, hc, m->bg_on, m->obj_on); }
        }
    }
    m->eval();
    if (beats && !wait_n) { m->vr_rvalid = 1; u64 a = (u64)blk << 2 | (4 - beats); m->vr_rdata = mix(a ^ (u64)vgen[mix(blk) % 1024] << 24); beats--; }
    else if (wait_n) wait_n--;
    else if (m->vr_req) { m->vr_ack = 1; blk = m->vr_blk; beats = 4; bool s = stall && vc >= 0 && vc % every == slot_at && vc >= l_from && vc <= l_to; wait_n = lat; if (hold && m->lq_bh) nhold++; else wait_n += g3; if (s && st_l != vc) { wait_n += stall; st_l = vc; } }
    // the 3D side: the line needed next is there
    bool r3 = ff && d3 > 0; if (r3) { if (rt) rt--; else if (rl < n3 && rl < need3 + 3) { rl++; rt = 300 + mix(now) % d3; } }
    m->l3d_next = ff && sk ? false : r3 ? rl > need3 : now >= t3[need3 > 230 ? 230 : need3];      // (a picture that isn't drawn has no 3D lines)
    m->cap_ready = (now * 5 % 17) != 3;
    m->eval();
    static int ko = 99; if (m->line_start && ko == 99) ko = 1 - (int)m->hc_o; hc = ko == 99 ? -1 : (int)m->hc_o + ko;
    ffn = m->idle && !dq && !vb && !m->ff_ev ? ffn + 1 : 0;
    vc = m->vcount;
    late += m->stat_late; if (m->bg_on || m->obj_on) jt++; else { if (jt > jmax) jmax = jt; jt = 0; }
    static bool go_q = false; if (go_q) { if (pic >= 0 && (r3 ? m->l3d_line >= rl : now < t3[m->l3d_line])) early3++; need3 = m->l3d_line + 1; nog++; } go_q = m->l3d_go;
    bool p = lq ? m->dma_hblank_m : m->dma_hblank;
    if (hc == HBL && vc < 192) hbt[vc] = now;
    if (p && pn < 192 && pic >= 0) { long d = now - hbt[pn]; dsum += d; if (d > dmax) dmax = d; }
    if (p) { npulse++; pn++; if (dw && pic >= 0) { if (dq) { dlost++; if (vb_) printf("picture %d line %d clock %d: a DMA start lost, %d words left, jobs %d %d\n", pic, vc, hc, dq, m->bg_on, m->obj_on); } else { dq = dw; dph = 4; dn = pn; } } }
    if (m->px_valid) {
        int l = m->px_line, s = slotv(l), e = m->px_eng;
        if (l > 210 && l < 237) nog += 1000000; else {
            if (np[e][s] != m->px_x) npu++;                                                  // (each line's pixels once and in order)
            px[e][s][m->px_x] = m->px_rgb | 0x80000000u; np[e][s]++; npix++;
            if (lq ? m->px_swap : m->swap) sw[s] |= 1 << e; else sw[s] &= ~(1 << e);
        }
    }
    if (m->cap_we && m->cap_ready) { caph += mix((u64)m->cap_addr << 16 | m->cap_data); ncap++; if (m->dbg) printf("C %05x %04x %d.%d\n", m->cap_addr, m->cap_data, vc, hc); }
    // nds_video's stage: a line is copied in wr clocks from its last pixel, one more may wait; a third, or pixels into a half still in use, is lost
    if (wr_t && !--wr_t && wr_w) { wr_w = false; wr_t = wrn(wr_l); }
    if (wr && m->px_valid && (pair_ || !m->px_eng) && m->px_line < 192) {
        if (m->px_x == 0 && wr_w) stage_lost++;
        if (m->px_x == 255) { if (!wr_t) wr_t = wrn(m->px_line); else if (!wr_w) { wr_w = true; wr_l = m->px_line; } else stage_lost++; }
    }
    if (m->dma_hb_wait && vc < 192 && lq) waitbad++;
    // nds_video shows line l from the start of line l + 3 on
    if (m->line_start && !sk) {
        int l = vc - 3; if (l >= 257) l -= 263;                                              // (260: line -6 of the next picture)
        bool ex = l < 0 && l >= -6 || l >= 192 && l < 211;
        if (ex) nsh[l + 19] = np[0][l + 19];                                                 // (an extra line without the 3D layer has no pixels: judged at the picture's end)
        if (pic >= 0 && l >= 0 && l < 192 && (np[0][l + 19] != 256 || np[1][l + 19] != 256)) {
            if (vb_) printf("picture %d line %d: %d and %d pixels\n", pic, l, np[0][l + 19], np[1][l + 19]);
            shown++; if (first_late == -99) first_late = l; last_late = l;
        }
    }
    u32 ra = (u32)m->l3d_line << 8 | m->l3d_ra;                                               // (the 3D line's memory takes the address at the edge)
    m->clk = 1; m->eval();
    m->px_full = wr_t && wr_w; m->dma_m_run = m->dma_m_pend = dq != 0; m->vwb_busy = vb != 0;
    { u64 h = mix((u64)pic << 20 | ra); m->l3d_rd = (h & 7 ? 0x1F000000u : (u32)(h >> 8 & 0x1F) << 24) | (h >> 16 & 0x3F3F3F); }
}
static int er = 1; static u64 wlast = 300;                             // (a read comes some clocks behind a write, as the fabric's, and none beside the clear after a reset)
static void io(int e, int a, u32 d, int be = 15) {   // (as the fabric: the address, the lanes and the kind of access a clock before the request)
    m->io_we = 1; m->io_addr = e << 10 | a >> 2; m->io_be = be; m->io_wdata = d; tick(); m->io_req = 1; tick(); m->io_req = 0; tick(); wlast = now; }
// (now and then the CPU reads a register on the way, in the HBlank and about the line's end more often: a read takes the parameter RAM's port from the sequencer)
static void until(int line, int clk) { long n = 0; while (!(vc == line && hc >= clk) && n++ < 1500000) {
        // (Fast Forward: to the HBlank or to the line's end, unless a write is wanted before it)
        if (ff && ffn > 16 && !m->ff_ev && (m->l3d_next || sk || vc >= 192 && vc < 215) && (hc < HBL ? vc != line || clk >= HBL : vc != line)) { m->ff_jump = 1; ffn = 0; tick(); m->ff_jump = 0; continue; }
        u64 h = mix(now * 77); if (!ff && now > wlast + 3 && h % (hc > 3200 && hc < 3400 || er && (hc > 4230 || hc < 40) ? 5 : 400) == 0) { m->io_we = 0; m->io_be = 15; m->io_addr = (h >> 12 & 0x41F); tick(); m->io_req = 1; tick(); m->io_req = 0; } tick(); }
    if (n > 1400000) { printf("STUCK at line %d\n", line); exit(3); } }
struct late_t { int e, a; u32 d; }; static late_t lw[8]; static int nlw = 0;                       // lt=1: the line's writes that wait for its HBlank
// oc=1: DISPCNT and MOSAIC (r_*: as they are to be, h_*: as the registers are now): the sprites' part of a write before the line's HBlank comes at the next line's
// start; one behind the HBlank is there at once (with LQO the sprites of line n + 1 have what stands in the registers at line n's start)
static u32 r_dc[2], r_mo[2]; static bool p_dc[2], p_mo[2];
static u32 h_dc[2], h_mo[2], on12[2] = {0x1000, 0x1000}; static int oe, wi;                   // (on12: DISPCNT bit 12)
static const u32 O_DC = 0x80F00070, O_MO = 0xF000;
static void flush(int L) { if (nlw) { until(L, 3640); for (int i = 0; i < nlw; i++) io(lw[i].e, lw[i].a, lw[i].d); nlw = 0; } }
static void wreg(int e, int a, u32 v, int c, u32 o, u32* r, u32* h, bool* p) { r[e] = v; p[e] = c >= 0 && c < HBL && oc == 1; if (p[e]) v = (v & ~o) | (h[e] & o); h[e] = v; io(e, a, v); }
static void dispc(int e, u32 v, int c) { wreg(e, 0x00, v, c, O_DC, r_dc, h_dc, p_dc); }
static void mosc(int e, u32 v, int c) { wreg(e, 0x4C, v, c, O_MO, r_mo, h_mo, p_mo); }
static void nextl() { for (int e = 0; e < 2; e++) { if (p_dc[e]) dispc(e, r_dc[e], -1); if (p_mo[e]) mosc(e, r_mo[e], -1); } }
static void one(int e, int c)   // one random register write (at clock c of a line; -1: in the vertical blank)
{
    // (MOSAIC, PA to PD and DISPCNT not between clock 3,800 and 2,700: the step to the next line reads them, with the queue at 4,256, without it behind the
    // line's first BG job, at 3,900 or later)
    u32 r = rnd(), k = rnd() % 11; if ((k == 4 || k == 6 || k == 8) && c >= 0 && (c < 2700 || c > 3800)) k = 0;
    if ((k == 2 || k == 7) && lt && c > 4060 || wi && c >= 0 && k > 1 && k != 5) k = 0;
    switch (k) {
    case 0: case 1: io(e, 0x10 + 4 * (r & 3), rnd() & 0x01FF01FF); break;                                  // scrolls (BG0: the 3D layer's too)
    case 2: { u32 v = rnd(); if (lt == 1 && c >= 0) lw[nlw++] = {e, 0x40, v}; else io(e, 0x40, v); break; } case 3: io(e, 0x48, rnd() & 0x3F3F3F3F); break;                      // windows
    case 4: mosc(e, rnd() & 0x0000FFFF, c); break;
    case 5: io(e, 0x50, (rnd() & 0x3FFF) | (rnd() & 0x1F1F) << 16); break;
    case 6: io(e, 0x20 + (r & 0x14), (rnd() & 0x00FF) | (rnd() & 0x00FF) << 16); break;                      // PA-PD (up to one pixel: more is too much for a line)
    case 7: { u32 v = rnd() & 0x000FFFFF; if (lt == 1 && c >= 0) lw[nlw++] = {e, 0x28 + (int)(r & 0x14), v}; else io(e, 0x28 + (r & 0x14), v); break; }                                           // BGxX, BGxY
    case 8: dispc(e, 0x00010000 | on12[e] | (e ? 0 : 8) | (r & 3) | (rnd() & 0x80F0EF70), c); break;                 // mode 0-3, layers, windows, the sprites' mapping; engine A: 3D
    case 9: io(e, 0x44, rnd()); break;
    default: io(e, 0x54, rnd() & 0x1F); break;
    }
}
static void po(int k, u32 a, u32 d) { cw = k; cw_a = a; cw_d = d; tick(); }
int main(int argc, char** argv)
{
    Verilated::commandArgs(argc, argv);
    for (int i = 1; i < argc; i++) { std::string s = argv[i]; size_t p = s.find('='); if (p != std::string::npos) A[s.substr(0, p)] = s.substr(p + 1); }
    lq = arg("lq", 1); lat = arg("lat", 1); stall = arg("stall", 0); every = arg("every", 8); slot_at = arg("at", 3); l_from = arg("from", 0); l_to = arg("to", 262);
    lt = arg("lt", 0); oc = arg("oc", 0); ow = arg("ow", 0); oe = arg("oe", 0); er = arg("er", 1); ff = arg("ff", 0); fw = arg("fw", 0); wi = arg("wi", 0);
    dw = arg("dw", 0); dc = arg("dc", 6); dk = arg("dk", 7); wr = arg("wr", 0); wx = arg("wx", 0); g3 = arg("g3", 0); hold = arg("hold", 0); pair_ = arg("pair", 0); d3 = arg("d3", -1); int nf = arg("frames", 6), seed = arg("seed", 1);
    int dp = arg("dbg", -1); bool fx = arg("x", 1), fs = arg("sk", 1); vb_ = arg("v", 0);
    FILE* f = fopen(A.count("out") ? A["out"].c_str() : "/dev/null", "w");
    m = new Vlq; m->rst = 1; m->ff_on = ff; m->powcnt1 = 0x0207; m->lcdc_ab = 1; m->mut = arg("mut", 0);
    for (int i = 0; i < 8; i++) tick();
    m->rst = 0;
    for (auto& t : t3) t = 0;
    until(214, 100);
    for (pic = 0; pic < nf; pic++) {
        until(215, 1); m->dbg = pic == dp;
        xl = fx && pic % 3 == 1; sk = fs && pic % 4 == 2; m->x230 = xl; m->skip = sk; m->ff_on = ff || sk;
        memset(px, 0, sizeof px); memset(np, 0, sizeof np); memset(sw, 0, sizeof sw); caph = 0; ncap = 0; pn = 0;
        rs = seed * 7919 + 77 + pic * 13; need3 = 0; rl = 0; rt = 4000; n3 = xl ? 230 : 192;
        // the 3D lines' times: long before their HBlanks, or (d3) after some of them
        { u64 t0 = now - hc, prev = 0; int n = xl ? 230 : 192;
          for (int i = 0; i < 232; i++) { int l = xl ? i - 19 : i; u64 hb = t0 + (u64)((l + 48) % 263) * LINE + HBL, h = mix((u64)seed << 40 | pic << 16 | (i + 7) << 24);
            // (at the end of the picture, and in the extra lines, a line waits for its 3D line only as long as the HBlank)
            long d = d3 >= 0 && h % 6 == 0 ? (long)((h >> 8) % ((l < 0 || l > 190) && d3 > 850 ? 851 : d3 + 1)) : -3000;
            u64 t = hb + d; if (t < prev) t = prev; if (i >= n || ff) t = 0; t3[i] = t; if (i < n) prev = t; } }
        for (int i = 0; i < 512; i++) if (pic == 0 || rnd() % 3 == 0) po(1, i, rnd() & 0x7FFF7FFF);
        for (int i = 0; i < 512; i++) if (pic == 0 || rnd() % 3 == 0) po(2, i, i & 1 ? rnd() & 0xF3FF : (rnd() & 0xC1FF1CFF & ~0x0200u) | (rnd() & 0x3E000000));
        v_a = rnd() % 1024; v_d = rnd(); vb = 6;
        dkind = 1 << (pic + 1) % 3; if (!(dk & dkind)) dkind = dk & 1 ? 1 : dk & 2 ? 2 : 4;
        for (int e = 0; e < 2; e++) {
            dispc(e, 0x00011F00 | (e ? 0 : 8) | (rnd() & 1), -1); for (int l = 0; l < 2; l++) io(e, 0x08 + 4 * l, rnd() & 0xFF7FFF7F);
            for (int k = 0; k < 20; k++) one(e, -1);
            io(e, 0x44, 0x20A010C0); if (xl && !e) dispc(e, 0x00011F08 | (rnd() & 3), -1);       // (with the 3D layer: the lines above)
        }
        // wi: one write a picture about the clock it is latched at (wi=3), else behind the HBlank of that line (1) or of the next (2). BG2 and BG3 affine, both windows
        int wl = wi ? 20 + (pic * 37) % 150 : -9, wc = 4240 + pic % 40, wk = pic / 40 % 3; u32 wd = wk < 2 ? rnd() & 0x000FFFFF : rnd() | 0x00404000;
        auto win = [&]() { io(wk & 1, wk == 0 ? 0x28 : wk == 1 ? 0x3C : 0x40, wd); };
        if (wi) for (int e = 0; e < 2; e++) { dispc(e, 0x00017F02 | (e ? 0 : 8), -1); io(e, 0x44, 0x00C000C0); io(e, 0x48, 0x000C1F03);
            for (int b = 0; b < 2; b++) { io(e, 0x20 + 16 * b, 0x00100100); io(e, 0x24 + 16 * b, 0x01000010); } }           // (near one pixel to one: every line is ready in time without the queue too)
        io(0, 0x64, rnd() % 2 ? 0x80000000u | (rnd() & 0x633F1F1F) : 0);                       // display capture
        if (vc > 240) { printf("the vertical blank's writes end at line %d\n", vc); return 3; }
        until(243, 5);
        for (int y = -19; y < 192; y++) {
            int L = y < 0 ? y + 263 : y; until(L, 5);
            nextl();
            u64 oh = mix((u64)seed << 40 | (u64)pic << 16 | (y - (ow == 1))); bool ot = ow && dkind != 2 && y - (ow == 1) >= 0 && y - (ow == 1) < 190 && oh % 3 == 0;      // (an OAM word)
            auto oam = [&]() { u32 a = oh >> 8 & 0x1FF, d = oh >> 32; ot = false; po(2, a, a & 1 ? d & 0xF3FF : (d & 0xC1FF1CFF & ~0x0200u) | (d >> 3 & 0x3E000000)); };
            m->swap = mix((u64)seed << 32 | pic * 1000 + y + 19) & 1;                          // before the line's HBlank: its own
            int n = y < 0 ? rnd() % 2 : 1 + rnd() % 4;                                         // writes at random clocks of the line and after its HBlank's copy
            int at[4]; for (int k = 0; k < n; k++) at[k] = 40 + (4100 * k + rnd() % 3900) / n;
            if (y >= 0 && rnd() & 1) at[n - 1] = 2700 + rnd() % 1100;
            for (int k = 0; k < n; k++) { int c = at[k]; if (c > 3140 && c < 3640) c = 3640; if (c > 4200) c = 4200; if (y == wl || y == wl + 1) c = c % 3000; if (ot && ow == 1 && c > 2400) { until(L, 2400); oam(); } if (c >= 3640) flush(L); until(L, c); if (y < 0) io(0, 0x10, rnd() & 0x01FF01FF); else one(rnd() & 1, c); }
            if (ot && ow == 1) { until(L, 2400); oam(); }
            flush(L); if (ot) { until(L, 3700); oam(); }
            if (oe && y >= 0 && y < 191) for (int e = 0; e < 2; e++) if (y % 16 == 3 + e || y % 16 == 9 - e) { until(L, 3820); on12[e] = y % 16 < 5 ? 0 : 0x1000; dispc(e, (r_dc[e] & ~0x1000u) | on12[e], hc); }
            // seven writes in a row over the line's last clocks, into registers that don't count there: they hold up the step to the next line, which then ends in that line (at line 262: the frame's reload)
            if (arg("eb", 1) && !wi && !ff && y < 191 && (y == -1 || mix((u64)seed << 40 | (u64)pic << 16 | (y + 777)) % 4 == 0)) { until(L, 4253); for (int k = 0; k < 7; k++) { u32 r = (u32)mix((u64)seed << 40 | (u64)pic << 20 | (y + 19) << 4 | k); if (y < 0) io(0, 0x10, r & 0x01FF01FF); else io(r >> 31, r >> 30 & 1 ? 0x54 : 0x10 + 4 * (r >> 9 & 3), r >> 30 & 1 ? r & 0x1F : r & 0x01FF01FF); } }
            if (wi && y == wl + (wi == 2)) { until(L, wi == 3 ? 4150 : 3640); while (wi == 3 && hc + (vc == L ? 0 : 4260) < wc) tick(); win(); }
        }
        until(214, 50); nextl();
        if (pn != 192) badpulse++;
        if (xl) for (int s = 0; s < 230; s++) if ((s >= 13 && s < 19 || s >= 211) && np[0][s] != nsh[s]) exl++;
        for (int y = -19; y < 211; y++) {
            if (y < 0 || y > 191 ? !xl : false) continue;
            int s = y + 19, want = mix((u64)seed << 32 | pic * 1000 + (y > 191 ? 191 : y) + 19) & 1;
            for (int e = 0; e < (y < 0 || y > 191 ? 1 : 2); e++) {
                u64 h = 7; for (int x = 0; x < 256; x++) h = mix(h ^ px[e][s][x]);
                bool lost = np[e][s] == 0;
                fprintf(f, "%d %d %d %d %016llx %s\n", pic, y, e, np[e][s], (unsigned long long)h, lost ? "-" : lq && (sw[s] >> e & 1) != want ? "SWAP" : "ok");
            }
        }
        fprintf(f, "%d capture %016llx DMA pulses %d\n", pic, (unsigned long long)caph, pn);
    }
    fclose(f);
    printf("%d pictures, %ld pixels (%ld out of order), %ld late marks, %ld lines not whole when shown (first %d, last %d); ", nf, npix, npu, late, shown, first_late, last_late);
    printf("DMA pulses %ld, %ld clocks behind their HBlank, at most %ld, %ld pictures without 192, %ld words, %ld starts lost, %ld words beside a job; ", npulse, npulse ? dsum / npulse : 0, dmax, badpulse, ndma, dlost, race);
    printf("%ld 3D lines read before they were there; %ld stage overruns; %ld clocks hb_wait in the picture; %ld extra lines too late; a line's jobs up to %ld clocks; %ld clocks held at a line's end; %ld blocks in the pause; %ld clocks in all\n", early3, stage_lost, waitbad, exl, jmax, held, nhold, (long)now);
    return 0;
}
