// nds_disp lockstep (sim/ds/disp_eq.sh): Vold (the version at REF) and Vnew
// (the working tree), both tb_disp_eq_top, get the same inputs every clock;
// every output is compared every clock (and the state copy into gpu2d while
// st_we). The inputs that answer outputs (VRAM blocks, the 3D layer, OAM
// grants) are computed from Vold's outputs, so they stay identical as long
// as the outputs do.
// Stimulus: CPU accesses of every 2D register at least two clocks apart (the
// bus fabric's rule), with bursts at HBlank and while the line sequencer
// runs (Q_PRE / Q_LOAD / Q_POST); palette and OAM writes; CPU OAM reads;
// VRAM block answers with latency jitter; capture back-pressure; engine
// power changes; resets (no CPU access for 4,000 clocks after one: the CPUs
// stay in reset while nds_top's BIOS loader runs).
//   tb_disp_eq [--cycles N] [--seed S] [--jitter N] [--race P] [--rst N (one reset in N clocks)]
//              [--en V (DISPCNT 12:8 written as V only)] [--old-en (the layer-enable model checks Vold too)]
//              [--no-cmp (no lockstep: only the layer-enable model)]
//              [--rpr (RPR against a version without it: no CPU write in a copy or step clock, a reference written whole and only while the
//                sequencer is idle, POWCNT1 the same)] [--wyr (WYR likewise: WINxV not at a line's start)] [--lat N (VRAM answer, 13)]
//              [--wxr (WXR likewise: WINxH not from a line's state copy to its end)]
//              [--cap (display captures: DISPCAPCNT seldom written, always with its enable, often read; every bank mapped)]
//              [--prd (PRD likewise: no CPU read of a word in u_pr while the sequencer may want the port)]
//              [--prhit (the opposite: while the sequencer works, nearly every access is such a read, as fast as the bus gives them; not in lockstep)]
//              [--crowd (many large OBJs on the lines drawn)] [--few (most OBJs off, the table's last four on the lines drawn)]
//              [--palhit (many palette writes, each to the word an engine reads in that clock: the read gives the old color)]
//              [--x230 (Vnew has TB_X230, Fill Screen's 38 extra lines: everything else of it must be as without them, on every clock; the CPU's reads
//                and the state words only outside the lines 192 to 262, where the extra lines load theirs).]
//              [--xboth (both have TB_X230): a random half of the pictures with the extra lines, everything compared.]
//              [--aff (affine layers inside their maps: modes 1-5, some 6, BG2 and BG3 mostly on, references under 512 pixels, steps under 2)]
// Vnew's layer enables are checked against the two-stage rule every Q_PRE
// (tb_disp_eq_top en_chk/en_err; R168 relaxed, plan-next 18). --en V keeps
// the enables constant so a version with a different enable latency (the
// three-stage one before the relax) runs in lockstep: after each reset the
// engines stay powered off until both DISPCNTs are written and a line has
// passed, so every enable stage holds V when an engine starts.
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <deque>
#include <string>
#include "Vold.h"
#include "Vnew.h"
#include "verilated.h"

typedef uint64_t u64;
typedef uint32_t u32;

static u64 rng_s = 1;
static u32 rnd() { rng_s ^= rng_s << 13; rng_s ^= rng_s >> 7; rng_s ^= rng_s << 17; return (u32)(rng_s >> 11); }
static u32 rn(u32 n) { return rnd() % n; }
static u64 mix(u64 x) { x ^= x >> 33; x *= 0xff51afd7ed558ccdull; x ^= x >> 33; x *= 0xc4ceb9fe1a85ec53ull; x ^= x >> 33; return x; }

struct In {
    u32 x230 = 0, skip = 0;
    u32 rst = 1, vram_wr = 0, l3d_rdata = 0, io_req = 0, io_cpu = 0, io_we = 0, io_be = 0, io_addr = 0, io_wdata = 0;
    u32 powcnt1 = 0x0203, lcdc_ab = 0, vr_ack = 0, vr_rvalid = 0, cap_ready = 1, pal_we = 0, oam_we = 0;
    u32 po_waddr = 0, po_wdata = 0, po_be = 0, oam_cre = 0;
    u64 vr_rdata = 0;
};

template <class M> static void apply(M* m, const In& i)
{
    m->tb_x230 = i.x230; m->tb_skip = i.skip; m->rst = i.rst; m->vram_wr = i.vram_wr; m->l3d_rdata = i.l3d_rdata;
    m->io_req = i.io_req; m->io_cpu = i.io_cpu; m->io_we = i.io_we; m->io_be = i.io_be; m->io_addr = i.io_addr;
    m->io_wdata = i.io_wdata; m->powcnt1 = i.powcnt1; m->lcdc_ab = i.lcdc_ab;
    m->vr_ack = i.vr_ack; m->vr_rvalid = i.vr_rvalid; m->vr_rdata = i.vr_rdata; m->cap_ready = i.cap_ready;
    m->pal_we = i.pal_we; m->oam_we = i.oam_we; m->po_waddr = i.po_waddr; m->po_wdata = i.po_wdata; m->po_be = i.po_be;
    m->oam_cre = i.oam_cre;
}

static u64 cyc = 0, errs = 0, ohash = 0;
static void omix(u64 v) { ohash = (ohash ^ v) * 0x100000001B3ull; ohash ^= ohash >> 29; }

#define CMP(name, cond) do { if ((cond) && (u64)a->name != (u64)b->name) { errs++; \
    if (errs <= 12) printf("cycle %llu: %s old %llx new %llx\n", (unsigned long long)cyc, #name, \
                           (unsigned long long)a->name, (unsigned long long)b->name); } } while (0)

// --x230: the DS's 192 lines on the same clocks with the same pixels and requests, the extra lines from engine A, 237 to 255 and 192 to 210
static u64 x_px[256], x_go = 0; static bool x_said = false;
// the extra lines' content: while the new side draws one, its 3D layer is one colour made of the line's number (0-229), so a pixel of that kind says
// which line it was drawn for
static bool xl3 = false; static u64 x_own = 0, x_oth = 0; static u32 x_l3 = 0;
static u32 x_code(int l) { return 31u << 24 | (u32)(63 - (l & 63)) << 16 | (u32)(40 + (l >> 6)) << 8 | (u32)(l & 63); }
static bool x_late = false; static int x_odd = -1; static u64 x_left = 0, x_mos = 0; static bool x_l191 = false;
static void compare_x(Vold* a, Vnew* b)
{
    bool xl = b->vcount >= 192, xp = b->px_valid && b->px_line >= 192, xg = b->l3d_go && xl;
    if (xp) {
        x_px[b->px_line]++;
        int l = b->px_line >= 237 ? b->px_line - 237 : b->px_line + 19, r = b->px_rgb & 63, g = b->px_rgb >> 6 & 63, bl = b->px_rgb >> 12 & 63;
        if (g >= 48 && g < 52 && r + bl == 63) { x_oth++; if (x_oth < 4) printf("cycle %llu: extra line %d shows the DS's line %d\n", (unsigned long long)cyc, l, r | (g - 48) << 6); }
        if (g >= 40 && g < 44 && r + bl == 63) { if ((r | (g - 40) << 6) == l) x_own++; else { x_oth++; if (x_oth < 4) printf("cycle %llu: extra line %d shows 3D line %d\n", (unsigned long long)cyc, l, r | (g - 40) << 6); } }
        bool up = b->vcount >= 244 || b->vcount == 0, dn = b->vcount >= 192 && b->vcount <= 211;
        if (b->px_eng || a->px_valid || !(b->px_line >= 237 ? up : b->px_line <= 210 && dn)) { errs++; if (errs <= 12) printf("cycle %llu: extra line %d engine %d in DS line %d\n", (unsigned long long)cyc, b->px_line, b->px_eng, b->vcount); }
    } else { CMP(px_valid, 1); CMP(px_eng, a->px_valid); CMP(px_line, a->px_valid); CMP(px_x, a->px_valid);
        // a picture's first odd line after a late line in it: the slow line before took its OBJ job's place, so it is drawn with whatever sprites lie in
        // line buffer 1: without the extra lines those of a line of the picture before, with them none with them none (line 262's job has read and cleared engine A's half: engine B has no such case)
        if (a->px_valid && !a->px_eng && (a->px_line & 1) && x_late && (x_odd < 0 || x_odd == a->px_line)) { x_odd = a->px_line; x_left += a->px_rgb != b->px_rgb; }
        else { if (a->px_valid && !a->px_eng && (a->px_line & 1)) x_odd = 256; CMP(px_rgb, a->px_valid); }
    }
    // (a picture so late that its lines are still drawn in the blank: the extra lines after it move a register step there, and with it what the CPU has written to MOSAIC and
    // DISPCNT by then: the OBJ mosaic's line, word 17's bits 23:16, may be another line of the blank until line 262 or a line with OBJs sets it again)
    if (a->stat_late && a->vcount >= 192 && a->vcount < 262) x_l191 = true;
    if (a->vcount == 262) { x_late = false; x_odd = -1; } else if (a->stat_late) x_late = true;
    if (b->l3d_go) xl3 = xg && !a->l3d_go;          // (a late line 191 starts in DS line 192 on both sides)
    if (xg) x_go++; else CMP(l3d_go, 1);
    CMP(vcount, 1); CMP(line_start, 1); CMP(irq_vblank, 1); CMP(irq_hblank, 1); CMP(irq_vcount, 1); CMP(io_rdata, !xl);
    CMP(dma_vblank, 1); CMP(dma_hblank, 1); CMP(dma_dstart, 1); CMP(dma_dstop, 1); CMP(dma_mmstop, 1); CMP(frame_start, 1);
    CMP(vr_req, 1); CMP(vr_blk, a->vr_req); CMP(cap_we, 1); CMP(cap_addr, a->cap_we); CMP(cap_data, a->cap_we);
    CMP(pal_cq, 1); CMP(oam_cgnt, 1); CMP(stat_late, 1); CMP(hurry2d, 1);
    static u64 gq = 0; CMP(oam_cq, gq); gq = a->oam_cgnt;                      // (a word read is one granted; else the port shows the resting OBJ engine's address)
    if (errs && !x_said) { x_said = true; printf("cycle %llu is in DS line %d, state old %d new %d, word %d of engine %d\n", (unsigned long long)cyc, a->vcount, a->q_state, b->q_state, a->st_addr, a->st_eng); }
    if (!xl) { CMP(st_we, 1); CMP(st_eng, a->st_we); CMP(st_addr, a->st_we); if (a->st_we && a->st_addr == 17 && x_l191) { x_mos += a->st_data != b->st_data; if ((a->st_data ^ b->st_data) & 0xFF00FFFFu) CMP(st_data, 1); } else CMP(st_data, a->st_we); }     // (262: the BG words are nobody's without the extra line)
}

static void compare(Vold* a, Vnew* b)
{
    CMP(l3d_go, 1); CMP(l3d_line, a->l3d_go); CMP(l3d_raddr, 1); CMP(io_rdata, 1); CMP(vcount, 1);
    CMP(line_start, 1); CMP(irq_vblank, 1); CMP(irq_hblank, 1); CMP(irq_vcount, 1);
    CMP(dma_vblank, 1); CMP(dma_hblank, 1); CMP(dma_dstart, 1); CMP(dma_dstop, 1); CMP(dma_mmstop, 1); CMP(frame_start, 1);
    CMP(vr_req, 1); CMP(vr_blk, a->vr_req); CMP(cap_we, 1); CMP(cap_addr, a->cap_we); CMP(cap_data, a->cap_we);
    CMP(pal_cq, 1); CMP(oam_cgnt, 1); CMP(oam_cq, 1);
    CMP(px_valid, 1); CMP(px_eng, a->px_valid); CMP(px_line, a->px_valid); CMP(px_x, a->px_valid); CMP(px_rgb, a->px_valid);
    CMP(stat_late, 1); CMP(hurry2d, 1); CMP(diag_d_ev, 1); CMP(diag_d_bgmax, 1); CMP(diag_v_start, 1); CMP(diag_v_stop, 1);
    CMP(diag_l2d_v, 1); CMP(diag_l2d_line, 1);
    CMP(st_we, 1); CMP(st_eng, a->st_we); CMP(st_addr, a->st_we);
    CMP(st_data, a->st_we && !(a->st_addr >= 7 && a->st_addr <= 10 && ((a->st_data ^ b->st_data) & 0x0FFFFFFFu) == 0)     // (words 7-10: 28 bits)
                 && !(a->st_addr == 20 && ((a->st_data ^ b->st_data) & 0x7FFFFFFFu) == 0));                               // (DISPCAPCNT's bit 31: gpu2d doesn't read it)
    if (a->px_valid) omix(cyc << 26 | (u64)a->px_eng << 25 | (u64)a->px_line << 8 | a->px_x), omix(a->px_rgb);
    if (a->cap_we) omix(cyc << 26 | a->cap_addr), omix(a->cap_data);
    if (a->st_we) omix(cyc << 6 | a->st_eng << 5 | a->st_addr), omix(a->st_data);
    if (a->vr_req && a->vr_ack) omix(cyc << 20 | a->vr_blk);
    omix(a->irq_hblank | a->irq_vblank << 2 | a->stat_late << 4 | (u64)a->io_rdata << 8);
}

int main(int argc, char** argv)
{
    Verilated::commandArgs(argc, argv);
    Verilated::fatalOnError(false);         // design checks ($error) are counted, not fatal
    u64 cycles = 3000000, seed = 1, rstp = 1000000;
    int jitter = 20, race = 30, lat = 13, dcyc = 16, maxq = 2;
    int en_v = -1; bool old_en = false, no_cmp = false, rpr = false, wyr = false, wxr = false, capt = false, aff = false, prd = false, prhit = false, crowd = false, few = false, palhit = false, x230 = false, xboth = false, xoff = false, xflip = false, skips = false; // --xoff: TB_X230 with the option off (everything compared); --xflip: on or off per frame, from line 215; --skip: Fast Forward leaves frames out
    u64 n_skip = 0, n_on = 0, ls_at = 0, n_over = 0;      // the last line's start; lines whose registers the sequencer had not taken by then
    for (int i = 1; i < argc; i++) {
        std::string s = argv[i];
        if (s == "--cycles" && i + 1 < argc) cycles = strtoull(argv[++i], 0, 0);
        else if (s == "--seed" && i + 1 < argc) seed = strtoull(argv[++i], 0, 0);
        else if (s == "--jitter" && i + 1 < argc) jitter = atoi(argv[++i]);
        else if (s == "--race" && i + 1 < argc) race = atoi(argv[++i]);
        else if (s == "--rst" && i + 1 < argc) rstp = strtoull(argv[++i], 0, 0);
        else if (s == "--en" && i + 1 < argc) en_v = strtol(argv[++i], 0, 0) & 0x1F;
        else if (s == "--old-en") old_en = true;
        else if (s == "--no-cmp") no_cmp = true;
        else if (s == "--rpr") rpr = true;
        else if (s == "--wyr") wyr = true;
        else if (s == "--wxr") wxr = true;
        else if (s == "--cap") capt = true;
        else if (s == "--aff") aff = true;
        else if (s == "--prd") prd = true;
        else if (s == "--prhit") prhit = true;
        else if (s == "--crowd") crowd = true;
        else if (s == "--few") few = true;
        else if (s == "--palhit") palhit = true;
        else if (s == "--x230") x230 = true;
        else if (s == "--xoff") xoff = true;
        else if (s == "--xflip") x230 = xflip = true;
        else if (s == "--xboth") x230 = xflip = xboth = true;
        else if (s == "--skip") skips = true;
        else if (s == "--lat" && i + 1 < argc) lat = atoi(argv[++i]);
    }
    rng_s = mix(seed * 7919 + 1) | 1;
    Vold* a = new Vold;
    Vnew* b = new Vnew;
    In in; in.x230 = x230 && !xoff;
    struct VReq { u32 blk; u64 beat[4]; int next; };
    std::deque<VReq> vq;
    u64 vend = 0, vver = 0;
    u64 rst_until = 6, quiet_until = 4006, next_io = 0, next_po = 0;
    u32 l3a = 0, l3line = 0;
    int burst = 0;
    // a CPU access: the request from the clock it is chosen, io_req the clock after,
    // as the bus fabric holds addr from S_GO's first clock (nds_disp's WH_RAM reads u_rb then)
    bool pend = false;
    u32 p_we = 0, p_cpu = 0, p_be = 0, p_wdata = 0;
    u64 n_chk = 0, n_wr = 0, n_rd = 0, n_pre = 0, n_px = 0, n_cap = 0, n_late = 0, n_rst = 0, n_st = 0;
    // --en: after a reset, engines off until both DISPCNTs hold V for a line (en_boot: bit e = engine e written)
    u32 en_boot = 0, pow_saved = 0x0203; u64 en_on = 0; bool en_wait = false;
    a->clk = 0; b->clk = 0;
    while (cyc < cycles) {
        if (en_v >= 0) {
            if (cyc < rst_until) {
                if (!en_wait) pow_saved = in.powcnt1;
                en_wait = true; en_boot = 0; en_on = 0; in.powcnt1 = 0;
            }
            if (en_wait && en_boot == 3 && !en_on) en_on = cyc + 2 * 4260;
            if (en_wait && en_on && cyc >= en_on) { en_wait = false; in.powcnt1 = pow_saved; }
        }
        // ---- inputs for this clock (before the outputs that answer)
        in.rst = cyc < rst_until;
        in.vram_wr = 0; in.io_req = 0; in.io_we = 0; in.pal_we = 0; in.oam_we = 0;
        if (pend && !in.rst) {
            in.io_req = 1; in.io_we = p_we; in.io_cpu = p_cpu; in.io_be = p_be; in.io_wdata = p_wdata;
        }
        pend = false;
        if (!in.rst && cyc >= quiet_until) {
            u32 q = a->q_state;
            bool seq = (q & 7) == 2 || (q & 7) == 3 || (q & 7) == 5;   // Q_PRE, Q_LOAD, Q_POST
            if (prhit && (q & 7) == 1) seq = true;                     // (Q_WAIT: a read in Q_PRE's first clock)
            bool hot = burst > 0 || (seq && (int)rn(100) < (prhit ? 60 : race));
            bool hit = prhit && seq && rn(16) != 0;
            if (cyc >= next_io && (hot || rn(24) == 0)) {
                if (burst > 0) burst--;
                pend = true;
                p_we = !hit && rn(100) < 88;
                p_cpu = !hit && rn(20) == 0;
                u32 w;
                switch (rn(8)) {
                case 0: w = rn(0x1C); break;
                case 1: w = 0x08 + rn(8); break;                       // affine parameters and references
                case 2: w = 0x04 + rn(4); break;                       // scroll
                case 3: w = 0x10 + rn(6); break;                       // windows, WINCNT, mosaic, blending
                case 4: { static const u32 ar[] = {0x00, 0x02, 0x03, 0x12, 0x14, 0x15, 0x1B}; w = ar[rn(7)]; break; }
                case 5: w = rn(2) ? 0x01 : 0x19; break;                 // DISPSTAT/VCOUNT, DISPCAPCNT
                default: w = rn(0x1C); break;
                }
                if (hit) { static const u32 pr[] = {0x00, 0x02, 0x03, 0x12, 0x14, 0x1B, 0x19}; w = pr[rn(7)]; }
                u32 e = rn(2);
                if (hit && w == 0x19) e = 0;
                if (en_wait && en_boot != 3) { w = 0x00; e = (en_boot & 1) ? 1 : 0; }
                in.io_addr = e << 10 | w;
                static const u32 bes[] = {0xF, 0xF, 0xF, 0x3, 0xC, 0x1, 0x2, 0x4, 0x8, 0x3, 0xC};
                p_be = bes[rn(11)];
                u32 d = rnd() ^ rnd() << 7;
                if (w == 0x00 && rn(4)) d = (d & ~0x30000u) | 0x10000u;   // mostly display mode 1
                if (x230 && w == 0x00 && e == 0 && rn(8)) { d = (d & ~0x30080u) | 0x10108u | (crowd || few ? 0x1000u : 0u); p_be = 0xF; }   // (engine A mostly with the 3D layer)
                if (w == 0x00 && rn(2)) d &= ~0x80u;                      // mostly no forced blank
                if (w == 0x19 && rn(2)) d &= 0x7FFFFFFFu;                  // capture often
                if (en_wait && en_boot != 3) { p_we = 1; p_cpu = 0; p_be = 0xF; en_boot |= 1u << e; }
                if (en_v >= 0 && w == 0x00 && p_we) d = (d & ~0x1F00u) | (u32)en_v << 8;
                if (capt && w == 0x19) { p_we = rn(100) < 8; p_be = 0xF; d |= 0x80000000u; }
                if (aff) {
                    if (w == 0x00) { d = (d & ~7u) | (rn(6) ? 1 + rn(5) : 6); if (rn(4)) d |= 0xC00u; }
                    else if (w == 0x08 || w == 0x09 || w == 0x0C || w == 0x0D) d &= 0x01FF01FFu;
                    else if (w == 0x0A || w == 0x0B || w == 0x0E || w == 0x0F) d &= 0x0001FFFFu;
                }
                p_wdata = d;
                {
                    bool ref = w == 0x0A || w == 0x0B || w == 0x0E || w == 0x0F;
                    u32 qs = q & 7;
                    if (rpr && ref && (p_be == 0x3 || p_be == 0xC)) p_be = 0xF;
                    if (rpr && (qs == 1 || qs == 2 || qs == 5 || (ref && qs != 0))) p_we = 0;
                    if (wyr && w == 0x11 && (cyc - ls_at >= 4255 || cyc - ls_at <= 4)) p_we = 0;
                    if (wxr && w == 0x10 && qs >= 3) p_we = 0;
                    if (prd && !p_we && !p_cpu && (qs != 0 || cyc - ls_at >= 4240 || cyc - ls_at <= 12)) in.io_addr = 0x01;
                }
                in.io_we = p_we; in.io_cpu = p_cpu; in.io_be = p_be; in.io_wdata = d;   // (the whole request, as the fabric holds it; nds_disp PRQ)
                if (p_we) n_wr++; else n_rd++;
                if (seq && (q & 8)) n_pre++;
                next_io = cyc + 2 + (hit ? (rn(3) ? 0 : rn(4)) : rn(4) ? rn(3) : rn(60));
            }
            // palette / OAM: writes, or a CPU OAM read waiting for its grant
            if (in.oam_cre) {
                if (a->oam_cgnt) in.oam_cre = 0;
            } else if (cyc >= next_po) {
                u32 k = rn(10);
                if (k == 0) { in.oam_cre = 1; in.po_waddr = rn(512); }
                else {
                    in.pal_we = k < 5; in.oam_we = k >= 5;
                    in.po_waddr = rn(512); in.po_wdata = rnd() ^ rnd() << 9;
                    static const u32 pbes[] = {0xF, 0xF, 0x3, 0xC, 0x1, 0x8};
                    in.po_be = pbes[rn(6)];
                    if (palhit && in.pal_we) { in.po_waddr = (rn(2) ? a->pal_ra : a->pal_ra >> 9) & 511; if (rn(2)) in.po_be = 0xF; }
                    u32 obj_l = x230 && a->vcount >= 192 ? 0 : a->px_line;             // (--x230: from line 192 on for line 0, which is drawn beside line 262's extra job)
                    if (crowd && in.oam_we && !(in.po_waddr & 1)) {      // OBJs of every type and size, two of five the largest, on the lines now drawn: the work limit ends many lines, at every place of an OBJ
                        static const u32 ty[] = {0, 0, 0, 1, 1, 3, 3, 2}; static const u32 hh[3][4] = {{8, 16, 32, 64}, {8, 8, 16, 32}, {16, 32, 32, 64}};
                        u32 big = rn(5) < 2, sh = big ? 0 : rn(3), sz = big ? 3 : rn(4), y = (obj_l + rn(12) - rn(hh[sh][sz] + 16)) & 0xFF;
                        in.po_wdata = y | ty[rn(8)] << 8 | rn(4) << 10 | rn(2) << 12 | rn(2) << 13 | sh << 14 | rn(512) << 16 | rn(32) << 25 | sz << 30;
                        in.po_be = 0xF;
                    }
                    if (few && in.oam_we && !(in.po_waddr & 1)) {        // most OBJs off, the table's last four and a few others on the lines now drawn: the prefetch scan gets to the table's end
                        static const u32 ty[] = {0, 0, 0, 1, 1, 3, 3, 2};
                        bool on = (in.po_waddr >> 1 & 127) >= 124 || rn(40) == 0;
                        in.po_wdata = ((obj_l + rn(12) - rn(24)) & 0xFF) | (on ? ty[rn(8)] : 2) << 8 | rn(4) << 10 | rn(2) << 12 | rn(2) << 13 | rn(3) << 14 | rn(512) << 16 | rn(32) << 25 | rn(4) << 30;
                        in.po_be = 0xF;
                    }
                }
                next_po = cyc + 1 + rn(palhit ? 8 : 40);
            }
            if (rn(30000) == 0) { in.vram_wr = 1; vver++; }
            if (rn(500000) == 0) in.lcdc_ab = rn(16);
            if (capt) in.lcdc_ab = 15;
            if (rn(2000000) == 0 && !en_wait && (!(rpr || wyr) || ((a->q_state & 7) == 0 && cyc - ls_at > 100 && cyc - ls_at < 3000))) in.powcnt1 ^= rn(2) ? 0x0002 : 0x0200;
            if (rn(rstp) == 0) { rst_until = cyc + 1 + rn(4); quiet_until = rst_until + 4000; n_rst++; }
        }
        if (in.rst) { in.oam_cre = 0; }
        in.cap_ready = rn(10) != 0;
        a->clk = 0; b->clk = 0;
        apply(a, in); apply(b, in); if (xl3) b->l3d_rdata = x_l3;
        a->eval(); b->eval();
        // ---- VRAM blocks (nds_vram's contract: in order, up to maxq)
        in.vr_ack = a->vr_req && (int)vq.size() < maxq;
        bool beat = !vq.empty() && vq.front().beat[vq.front().next] == cyc;
        in.vr_rvalid = beat;
        if (beat) in.vr_rdata = mix((u64)vq.front().blk << 2 | vq.front().next | vver << 24);
        apply(a, in); apply(b, in); if (xl3) b->l3d_rdata = x_l3;
        a->eval(); b->eval();
        if (x230 && !xboth) compare_x(a, b); else if (!no_cmp) compare(a, b);
        if (Verilated::gotError() && !n_chk) { n_chk = cyc; printf("cycle %llu: a design check failed\n", (unsigned long long)cyc); }
        if (a->px_valid) n_px++;
        if (a->cap_we && in.cap_ready) n_cap++;
        if (a->stat_late) n_late++;
        if (a->st_we) n_st++;
        if (a->line_start) {
            ls_at = cyc;
            if (a->vcount == 215) { if (xflip) in.x230 = rn(2); if (skips) in.skip = rn(3) == 0; n_skip += in.skip; n_on += in.x230; }
            if ((a->q_state & 7) >= 1 && (a->q_state & 7) <= 3) n_over++;
            // a burst of CPU writes right after this line's HBlank, now and then
            if ((int)rn(100) < race) burst = 2 + rn(12);
        }
        bool acc = a->vr_req && in.vr_ack;
        u32 blk = a->vr_blk;
        l3a = a->l3d_raddr; l3line = a->l3d_line; int l3b = b->l3d_line;
        a->clk = 1; b->clk = 1;
        a->eval(); b->eval();
        cyc++;
        in.l3d_rdata = (u32)mix((u64)l3line << 8 | l3a); x_l3 = x_code(l3b);
        if (x230 && (l3line < 4 || l3line > 187)) in.l3d_rdata = x_code(l3line) + (8 << 8);        // (the DS's lines beside the extra ones: never theirs)

        if (beat && ++vq.front().next == 4) vq.pop_front();
        if (in.rst) { vq.clear(); vend = 0; }
        else if (acc) {
            VReq r; r.blk = blk; r.next = 0;
            u64 st = cyc + lat + (jitter ? rn(jitter + 1) : 0);
            if (jitter && rn(16) == 0) st += 30 + rn(16);
            if (st < vend) st = vend;
            for (int k = 0; k < 4; k++) r.beat[k] = st + k * (dcyc / 4);
            vend = st + dcyc;
            vq.push_back(r);
        }
        if (errs > 50) break;
    }
    printf("disp_eq: %llu cycles, %llu CPU writes, %llu reads (%llu in a Q_PRE copy step), %llu state words, %llu pixels, "
           "%llu captures, %llu late lines, %llu resets; hash %016llx: %llu mismatches\n",
           (unsigned long long)cyc, (unsigned long long)n_wr, (unsigned long long)n_rd, (unsigned long long)n_pre,
           (unsigned long long)n_st, (unsigned long long)n_px, (unsigned long long)n_cap, (unsigned long long)n_late,
           (unsigned long long)n_rst, (unsigned long long)ohash, (unsigned long long)errs);
    if (skips || xflip) printf("layer frames: %llu skipped, %llu with the extra lines\n", (unsigned long long)n_skip, (unsigned long long)n_on);
    if (xboth) x230 = false;
    if (x230 && !n_late && (x_left || x_mos)) { errs++; printf("layer left: without a late line\n"); }      // (they only follow late lines)
    if (x230) printf("layer left: %llu pixels of leftover sprites in a line whose OBJ job never ran, %llu mosaic words after late lines in the blank\n", (unsigned long long)x_left, (unsigned long long)x_mos);
    if (x230) {
        u64 up = 0, dn = 0, part = 0; for (int l = 192; l < 256; l++) { (l >= 237 ? up : dn) += x_px[l]; part += x_px[l] % 256 != 0; }
        printf("layer extra: %llu jobs, %llu pixels above, %llu below, %llu lines not whole; %llu pixels of their own 3D line, %llu of another\n", (unsigned long long)x_go, (unsigned long long)up, (unsigned long long)dn, (unsigned long long)part, (unsigned long long)x_own, (unsigned long long)x_oth);
        if (!x_go || part || x_oth || !x_own) errs++;
    }
    printf("layer enables: new %u checks, %u off the two-stage rule; old %u checks, %u off it%s\n",
           (unsigned)b->en_chk, (unsigned)b->en_err, (unsigned)a->en_chk, (unsigned)a->en_err,
           old_en ? "" : " (old not judged)");
    bool en_bad = b->en_err != 0 || b->en_chk == 0 || (old_en && a->en_err != 0);
    if (en_bad) errs++;
    if (b->rp_chk || b->wy_chk)
        printf("layer rules: reference points %u words, %u off the rule; window words %u, %u wrong; %llu lines taken after the next one's start\n",
               (unsigned)b->rp_chk, (unsigned)b->rp_err, (unsigned)b->wy_chk, (unsigned)b->wy_err, (unsigned long long)n_over);
    if (b->wx_chk) printf("layer edges: %u lines, %u off the rule\n", (unsigned)b->wx_chk, (unsigned)b->wx_err);
    if (b->pd_chk) printf("layer port: %u words, %u off the rule; %u CPU reads in a sequencer's clock\n", (unsigned)b->pd_chk, (unsigned)b->pd_err, (unsigned)b->pd_col);
    if (b->rp_err || b->wy_err || b->wx_err || b->pd_err) errs++;
    if (n_chk) printf("(a design check failed at cycle %llu: an $error in a model, see above; not a mismatch)\n", (unsigned long long)n_chk);
    printf(errs ? "FAIL\n" : "PASS\n");
    a->final(); b->final();
    delete a; delete b;
    return errs ? 1 : 0;
}
