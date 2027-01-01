// gpu3d_gxfin alone against the DS's (melonDS's) formulas: random vertices up to the extremes a drawn polygon can hold
// (0 <= W < 2^24, |X|, |Y|, |Z| <= W), random lists (separate polygons, strips with their reused pair, clip lists of up to ten in
// groups 8-31), viewport, W-buffer and DISP_1DOT_DEPTH changes, polygons dropped, and stalls on every side.
//   tb POLYGONS [SEED]
// FD (the build's -CFLAGS): the engine's divisions on the unit's rows at random moments, 1 as the microcode asks for them, 2 as gpu3d_gxclip does.
// The driver keeps the engine's rules: a slot group is written again only once the last job that uses its vertex has ended; the front
// writes only where hold was low the clock before and never over a group word of the microcode's; a stop runs with no job left.
#include "Vgpu3d_gxfin.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <algorithm>
#include <vector>
#include <cstring>
#ifndef FD
#define FD 0
#endif
typedef uint32_t u32; typedef int32_t s32; typedef int64_t s64; typedef uint64_t u64;
static u64 s_ = 88172645463325252ull;
static inline u64 rnd() { s_ ^= s_ << 13; s_ ^= s_ >> 7; s_ ^= s_ << 17; return s_; }
static inline u32 rn(u32 n) { return (u32)((rnd() >> 16) % n); }

struct Vp { u32 v0 = 0, v3 = 0, v4 = 256, v5 = 192; };
struct Res { u32 fx, fy, z24; bool gt, gtu; };                                // (gtu: DISP_1DOT_DEPTH changed while it was made)
struct Vtx { s32 c[3]; u32 w, col[3], s, t; Res r; int g; long last; };       // last: the last polygon that uses it
static Res fin(const Vtx& v, const Vp& p, bool wb, u32 zdl) {                 // (the old unit's: gpu3d_gxfu; build/fin/arith)
    Res r; u32 W = v.w; r.gt = (W >> 9) > zdl; r.gtu = false;
    if (!W) { r.fx = r.fy = 0; r.z24 = wb ? 0 : 0x7FFE00; return r; }
    u32 px = (u32)v.c[0] + W, py = W - (u32)v.c[1], den = W; bool big = W > 0xFFFF;
    if (big) { px >>= 1; py >>= 1; den >>= 1; }
    den <<= 1;
    r.fx = ((u32)(px * p.v4) / den + p.v0) & 0x1FF;
    r.fy = ((u32)(py * p.v5) / den + p.v3) & 0xFF;
    s32 Z = v.c[2]; bool n = Z < 0; u64 az = n ? (u32)-Z : (u32)Z;
    u32 q = (u32)((az << 14) / W), z = ((q ^ (n ? 0x7FFFFF : 0)) + (n ? 0x4000 : 0x3FFF)) & 0x7FFFFF;
    r.z24 = (z >> 22) & 1 ? 0 : (z >> 15) & 0x7F ? 0xFFFFFF : (z & 0x7FFF) << 9;
#ifdef VTXZ                                                                    // (the DS's: docs/results/mister-core-20261230)
    s64 u = (s64)((az << 17) / W); r.z24 = (u32)((((n ? -u : u) + 0x20000) * 0x7FFF) >> 18) << 9;
#endif
    return r;
}
struct Rec { bool vtx; u32 w[4]; };
static u32 col9(u32 c) { u32 k = (c >> 12) & 31; return k ? k << 4 | 15 : 0; }

static s32 coord(u32 W) {
    u64 k = rnd();
    switch (k & 15) {
        case 0: return W; case 1: return -(s32)W; case 2: return 0; case 3: return W ? (s32)W - 1 : 0; case 4: return W ? 1 - (s32)W : 0;
        case 5: { u32 e = (k >> 8) % 40; return e <= W ? (s32)(W - e) : 0; }
        case 6: { u32 e = (k >> 8) % 40; return e <= W ? -(s32)(W - e) : 0; }
        case 7: { s32 e = (s32)((k >> 8) % 65) - 32; return (u32)abs(e) <= W ? e : 0; }
        default: return (s32)((s64)((k >> 8) % (2ull * W + 1)) - (s64)W);
    }
}
static Vtx vrnd(const Vtx* like) {
    Vtx v; u64 k = rnd(); u32 W;
    if (like && !(k & 3)) v = *like;                                          // a second vertex at the same place (the 1-dot rule, equal bounds)
    else {
        W = (u32)((k >> 8) & 0xFFFFFF) >> ((k >> 34) % 25);
        switch ((k >> 40) & 31) { case 0: W = 1u << ((k >> 48) % 24); break; case 1: W = (1u << ((k >> 48) % 25)) - 1; break; case 2: W = 0xFFFF + ((k >> 48) % 5); break; case 3: W = 0; break; default: break; }
        v.w = W; for (int i = 0; i < 3; i++) v.c[i] = coord(W);
        if (like && !(k >> 60 & 3)) { v.c[1] = like->c[1]; v.w = like->w; if ((u32)abs(v.c[0]) > v.w) v.c[0] = like->c[0]; if ((u32)abs(v.c[2]) > v.w) v.c[2] = like->c[2]; }
    }
    for (int i = 0; i < 3; i++) v.col[i] = rn(5) ? (rn(32) << 12 | 0xFFF) : 0;
    v.s = rnd() & 0xFFFF; if (v.s & 0x8000) v.s |= 0xFFFF0000; v.t = (rnd() >> 7) & 0xFFFF; if (v.t & 0x8000) v.t |= 0xFFFF0000;
    v.g = -1; v.last = -1; return v;
}

// the engine's divisions (FDIV): a poll until dv_busy is low, the operands, a poll until it is low again, the quotient
struct Div {
    int st = 0, wait = 20, read = 0, opr = 0; u32 want = 0; long n = 0, eq = 0, lat = 0, t0 = 0;
    u64 num = 0; u32 den = 1;
    void ops() {
        u64 k = rnd(); den = (u32)rnd() >> (k & 31); if (!den) den = 1;
        if ((k >> 8 & 7) == 0) den = 1u << (k >> 16 & 31); if ((k >> 8 & 7) == 1) den = 0xFFFFFFFFu - (u32)(k >> 16 & 3);
        switch (k >> 24 & 15) { case 0: num = den; break; case 1: num = 0; break; case 2: num = den - 1; break; case 3: num = 1 <= den; break; case 4: num = den / 2; break; default: num = rnd() % ((u64)den + 1); }
        want = (u32)((num << 31) / den); eq += num == den;
    }
    // before the clock's evaluation: busy is a function of registers
    template <class T, class E> void step(T* t, long clk, E err) {
        bool b = t->dv_busy; t->dv_poll = 0; t->dv_go = 0; t->dv_n = rnd() & 0x1FFFFFFFFull; t->dv_d = (u32)rnd();
        if (read && !--read && t->dv_q != want) err("quotient", t->dv_q, want);
        auto go = [&]() { ops(); t->dv_go = 1; t->dv_n = num; t->dv_d = den; n++; t0 = clk; };
        switch (st) {
            case 0: if (wait) { wait--; break; } st = 1; opr = rn(3) ? 0 : rn(12); [[fallthrough]];
            case 1: t->dv_poll = 1; if (opr) { opr--; break; }                // (gpu3d_gxclip asks before it has the operands)
                    if (b) break;
                    if (FD == 2) { go(); st = 4; } else { st = 2; wait = rn(4) ? 1 : 1 + rn(6); } break;
            case 2: if (--wait) break; st = 3; break;                         // (the microcode's: the poll's word, then the division's two clocks on)
            case 3: go(); st = 5; wait = rn(3) ? 1 : 1 + rn(20); break;
            case 4: wait = rn(3) ? 0 : rn(20); st = 6; break;                 // (gpu3d_gxclip's first clock)
            case 5: if (wait) { wait--; break; } t->dv_poll = 1; if (b) break;
                    lat += clk - t0; read = 2 + rn(3); st = 0; wait = read + (rn(6) ? rn(6) : rn(200)); break;
            default: if (wait) { wait--; break; } if (b) break;
                    t->dv_poll = 1; lat += clk - t0; if (t->dv_q != want) err("quotient", t->dv_q, want);
                    if (rn(3)) { go(); st = 4; } else { st = 0; wait = 1 + (rn(6) ? rn(6) : rn(200)); }
        }
    }
};
struct Poly { std::vector<int> e; std::vector<int> nv; bool strip; int cs; int stop; };   // e: vertex ids; nv: the front's new ones; stop: 1 a stop before it

int main(int argc, char** argv) {
    long np = argc > 1 ? atol(argv[1]) : 100000; if (argc > 2) s_ ^= strtoull(argv[2], 0, 0) * 0x9E3779B97F4A7C15ull;
    for (int i = 0; i < 20; i++) rnd();
    long trc = getenv("TRC") ? atol(getenv("TRC")) : 0;                        // (the clocks around one polygon)
    Vgpu3d_gxfin* t = new Vgpu3d_gxfin; t->clk = 0; t->rst = 1;
    static u32 rf[2048]; memset(rf, 0, sizeof rf);
    long clocks = 0, bad = 0, nrec = 0, nvtx = 0, nkey = 0, nclip = 0, nstr = 0, nkill = 0, nstop = 0, nzd = 0, nsame = 0;
    // ---- models
    Vp vp; bool wb = false; u32 zdl = 0x7FFF, facing = 0, trt = 0, tra = 0, texpal = 0;
    static Vtx V[4096]; u32 vc = 0;                                           // (a ring: the live ones are the last few dozen)
    auto addv = [&](const Vtx& v) { int i = (int)(vc++ & 4095); V[i] = v; return i; };
    std::deque<Rec> want; bool busy_g[8] = {0}; int own_g[8]; for (int& x : own_g) x = -1;
    // ---- agents
    struct W { u32 a, d; bool ev; int vid; };
    std::deque<W> fq; bool f_v = false; W f_w{};                              // the front's words, the one on the port
    struct Op { int k; u32 a, d; };                                           // 0 write, 1 idle, 2 request, 3 wait for phase 0, 4 kill, 5 wait for phase 1, 6 DISP (the job's end), 7 zdl, 8 vertex end of the microcode's
    std::deque<Op> mq; bool o_v = false, m_v = false; Op o_w{}, m_w{};
    bool o_ev = false, m_ev = false;
    std::deque<Poly> tok; bool job = false; Poly cur; int phase = 0; Poly nxt; bool have = false; size_t nvi = 0; bool stop_wait = false, stop_run = false;
    std::vector<int> strip;                                                   // the strip's last two vertices
    bool strip_cull = true; long pid = 0, jid = 0; bool zd_inp0 = false, p0run = false;
    bool po_v = false, po_t = false; u32 o[4] = {0};
    u32 key = 0; bool key_v = false; u32 rd_a = 0; bool rd_v = false;
    int stall_po = 0, stall_wf = 0, gap = 0, pace = 1;
    std::vector<int> list; int cs = 0; u32 want_key = 0; bool key_any = false; std::vector<Rec> recs; bool willkill = false; int again = 0;
    bool rvm = false; int stj = 0;                                            // the unit's rv: a viewport write, and no eight jobs since without a write that makes vertices anew
    u32 zd_new = 0; int zd_at = 0; u32 qa = 0;
    Div dv;
    auto err = [&](const char* m, u32 a = 0, u32 b = 0) { if (bad++ < 20) printf("clock %ld polygon %ld: %s %08x %08x\n", clocks, jid, m, a, b); };
    // the job of a list: its micro-operations and what must come out
    auto build = [&](Poly& p) {
        list = p.e; cs = p.cs;
        for (size_t i = 0; i < list.size(); i++) {
            if (rn(24) == 0) mq.push_back({0, 0x171 + (u32)i, 0x1200u | rn(32) << 4});                      // (a marked word: the list does not take it)
            // (a clipped strip's first two come from the cull; the clip then writes only its copies' groups, marked)
            mq.push_back({0, 0x171 + (u32)i, again && (int)i < cs ? 0x1240u + 16 * (u32)i : 0x200u | (u32)V[list[i]].g << 4});
            if (rn(12) == 0) mq.push_back({1, 0, 0});
        }
        mq.push_back({0, 0x0E6, (u32)list.size()});
        if (!again) { mq.push_back({0, 0x0ED, (u32)cs}); if (++stj > 9) rvm = false; }                       // (one a job)
        if (rn(3) == 0) mq.push_back({0, 0x0EA, facing = rn(2)});
    };
    auto expect = [&]() { key_any = false;                                                     // at phase 0's request: the words with the state it finds
        u32 ytop = 192, it = 0, ybot = 0, xbot = 0, ib = 0, ws = 0; bool deg = false, zd = true;
        for (size_t i = 0; i < list.size(); i++) {
            Vtx& v = V[list[i]];
            // (a reused pair keeps FX and FY; its depth and W > limit are the polygon's: melonDS's FinalZ, ZeroDotWLimit)
            Res n = fin(v, vp, wb, zdl); if ((int)i < cs) { n.fx = v.r.fx; n.fy = v.r.fy; if (rvm) key_any = true; } v.r = n;
            if (v.r.fy < ytop) { ytop = v.r.fy; it = i; }
            if (v.r.fy > ybot || v.r.fy == ybot && v.r.fx > xbot) { ybot = v.r.fy; xbot = v.r.fx; ib = i; }
            ws |= v.w; deg |= !v.w; zd &= v.r.gt && v.r.fx == V[list[0]].r.fx && v.r.fy == V[list[0]].r.fy;
        }
        // (the bounds start at {0, 0} and 192: a list whose every vertex is at 0, 0 keeps index 0)
        want_key = (u32)zd << 31 | (u32)(trt | tra) << 16 | ybot << 8 | ytop;
        recs.clear();
        Rec h; h.vtx = false; h.w[0] = rf[0x0D3]; h.w[1] = rf[0x0D4];
        h.w[2] = (ytop & 127) << 25 | ib << 21 | it << 17 | (u32)list.size() << 13 | texpal;
        h.w[3] = (u32)(deg || ybot >= 193) << 11 | (u32)wb << 10 | facing << 9 | ybot << 1 | ytop >> 7;
        recs.push_back(h);
        int j = 5; while (j > 0 && !((ws >> (4 * j)) & 15)) j--;
        for (int id : list) {
            Vtx& v = V[id]; Rec r; r.vtx = true;
            u32 fw = j >= 3 ? (v.w >> (4 * (j - 3))) & 0xFFFF : (v.w << (4 * (3 - j))) & 0xFFFF;
            u32 z = wb ? (v.w & 0xFFFF00) | (j == 5 ? 0 : v.w & 0xF0) | (j >= 4 ? 0 : v.w & 15) : v.r.z24;
            u32 R9 = col9(v.col[0]), G9 = col9(v.col[1]), B9 = col9(v.col[2]);
            u64 lo = (u64)v.r.fx | (u64)v.r.fy << 9 | (u64)z << 17 | (u64)fw << 41;           // {.., R9[6:0], F16, z24, FY8, FX9}
            lo |= (u64)(R9 & 127) << 57;
            u64 hi = (u64)(R9 >> 7) | (u64)G9 << 2 | (u64)B9 << 11 | (u64)(v.s & 0xFFFF) << 20 | (u64)(v.t & 0xFFFF) << 36;
            r.w[0] = (u32)lo; r.w[1] = (u32)(lo >> 32); r.w[2] = (u32)hi; r.w[3] = (u32)(hi >> 32); recs.push_back(r);
        }
    };
    auto pushv = [&](Vtx& v, int id, bool micro) {                            // a vertex's nine words, the position last (W the very last: the engine's)
        static const int ord[9] = {4, 5, 6, 8, 9, 0, 1, 2, 3};
        for (int k = 0; k < 9; k++) {
            int w = ord[k]; u32 d = w < 3 ? (u32)v.c[w] : w == 3 ? v.w | (rn(3) ? 0 : 0) : w < 7 ? v.col[w - 4] : w == 8 ? v.s : v.t;
            W x{0x200u | (u32)v.g << 4 | (u32)w, d, k == 8, id};
            if (micro) mq.push_back({k == 8 && v.g < 8 ? 8 : 0, x.a, x.d}); else fq.push_back(x);
        }
    };
    auto newpoly = [&]() {                                                    // the next polygon of the stream
        Poly p; p.cs = 0; p.stop = rn(12) == 0; int n;
        p.strip = !strip.empty() && !p.stop ? rn(8) != 0 : rn(3) == 0;
        if (p.strip && strip.size() >= 2) {                                   // on with the strip: its last pair and one or two new ones
            n = rn(3) == 0 ? 2 : 1; p.e = {strip[strip.size() - 2], strip[strip.size() - 1]};
            if (rn(4) == 0) std::swap(p.e[0], p.e[1]);
        } else { strip.clear(); n = 3 + rn(2); }
        for (int k = 0; k < n; k++) {
            Vtx v = vrnd(p.e.empty() ? nullptr : &V[p.e[rn(p.e.size())]]); int i = addv(v); p.e.push_back(i); p.nv.push_back(i);
        }
        for (int id : p.e) V[id].last = pid;
        if (p.strip) { if (strip.size() >= 2) nstr++; strip.assign(p.e.end() - 2, p.e.end()); } else strip.clear();
        pid++; return p;
    };
    auto release = [&](long done) {                                           // groups whose vertex no later polygon can use
        for (int g = 0; g < 8; g++) if (busy_g[g] && own_g[g] >= 0) {
            bool instrip = false; for (int id : strip) instrip |= id == own_g[g];
            if (V[own_g[g]].last >= 0 && V[own_g[g]].last <= done && !instrip) { busy_g[g] = false; own_g[g] = -1; }
        }
    };
    mq = {{0, 0x167, vp.v0}, {0, 0x168, (vp.v3 + vp.v5) & 255}, {0, 0x169, vp.v4}, {0, 0x16A, (u32)-(s32)vp.v5}, {0, 0x0DD, 0}, {0, 0x0D6, 0}, {0, 0x0EA, 0}, {0, 0x0E2, 0}, {0, 0x0E3, 0}};
    long jobs_done = -1; bool lastculled = true; int idle = 0;
    while (jobs_done + 1 < np || !want.empty() || job) {
        if (clocks == 4) t->rst = 0;
        // ------------------------------------------------ this clock's inputs, from registers
        t->eval();
        bool hold = t->hold, cond = t->cond;
        // the microcode: I clock
        bool i_we = false, i_run = false, i_x = false, i_kill = false, i_disp = false, i_ev = false; Op i_op{};
        if (clocks > 8) {
            if (!mq.empty()) {
                Op& q = mq.front();
                switch (q.k) {
                    case 0: case 8: i_we = true; i_op = q; i_ev = q.k == 8; mq.pop_front(); break;
                    case 1: mq.pop_front(); break;
                    case 2: i_run = true; mq.pop_front(); break;
                    case 3: case 5: i_run = true; i_x = q.k == 5; break;      // (popped below once cond is low)
                    case 4: i_kill = true; mq.pop_front(); break;
                    case 6: i_disp = true; mq.pop_front(); break;
                    default: mq.pop_front();
                }
            } else if (!job) i_disp = true;
        }
        t->run = i_run; t->xarg = i_x; t->kill = i_kill; t->disp = i_disp;
        t->can = !o_v && !m_v;
        t->we_m = m_v; t->f_u2 = f_v; t->ev = f_v && f_w.ev || m_ev;
        t->we = m_v; t->wa = m_v ? m_w.a : 0x7FF; t->wd = m_v ? m_w.d : 0;
        bool wf = !m_v && stall_wf == 0; t->wfree = wf;
        t->wa2 = f_v ? f_w.a : m_v ? m_w.a : 0x7FF; t->wd2 = f_v ? f_w.d : m_v ? m_w.d : (u32)rnd();
        if (m_v && f_v && (m_w.a >> 9) == 1) err("the bench: the front over a group word");
        t->zdw = zd_at == 1; t->zdl = zdl;
        t->qa = qa; t->po_valid = po_v; bool prdy = stall_po == 0; t->po_ready = prdy;
        t->dv_poll = 0; t->dv_go = 0; t->dv_n = 0; t->dv_d = 0;
        if (FD && clocks > 8) dv.step(t, clocks, err);
        t->eval();
        hold = t->hold; cond = t->cond;
        // ------------------------------------------------ outputs of this clock
        if (t->cw && wf) {
            if (t->cwa != 0x60) err("key address", t->cwa); key = t->cwd; key_v = true; nkey++;
            if (key != want_key && !((zd_inp0 || key_any) && !((key ^ want_key) & 0x7FFFFFFF))) err("key", key, want_key);
        }
        u32 owd = t->owd; bool ow = t->ow; int owk = t->owk;
        if (po_v && prdy) {
            Rec r; r.vtx = po_t; for (int k = 0; k < 4; k++) r.w[k] = ow && owk == k ? owd : o[k];
            if (ow && (owk == 0 || !po_t)) err("a record's word 0 (or a header's) in its push clock", owk);
            if (r.vtx) {                                                      // gpu3d_gxfin_rec
                u32 a = r.w[0], b = r.w[1], c = r.w[2], d = r.w[3], z = (b >> 18) << 10 | (b >> 9 & 1) << 9 | (a >> 17 & 0x1FF);
                auto c9 = [](u32 x) { return (x >> 26 & 31) << 4 | (x >> 31 ? 15 : 0); };
                u32 R = c9(c), G = c9(d), B = c9(a);
                u64 lo = (u64)(b & 0x1FF) | (u64)(b >> 10 & 255) << 9 | (u64)z << 17 | (u64)(a & 0xFFFF) << 41 | (u64)(R & 127) << 57;
                u64 hi = (u64)(R >> 7) | (u64)G << 2 | (u64)B << 11 | (u64)(c & 0xFFFF) << 20 | (u64)(d & 0xFFFF) << 36;
                r.w[0] = (u32)lo; r.w[1] = (u32)(lo >> 32); r.w[2] = (u32)hi; r.w[3] = (u32)(hi >> 32);
            }
            if (want.empty()) err("a record nobody asked for");
            else {
                Rec& w = want.front();
                if (w.vtx != r.vtx) err("record type"); else for (int k = 0; k < 4; k++) if (w.w[k] != r.w[k]) { err(r.vtx ? "vertex word" : "header word", r.w[k], w.w[k]); break; }
                want.pop_front(); nrec++;
            }
        }
        if (t->rd) { rd_a = t->ra; rd_v = true; } else rd_v = false;
        bool push = t->opush, ptype = t->optype;
        if (trc && jid >= trc - 3 && jid <= trc) {
            if (t->we_m || t->f_u2) printf("T %ld j%ld %s wa %03x wd %08x wa2 %03x wd2 %08x%s\n", clocks, jid, t->f_u2 ? t->we_m ? "both " : "front" : "micro", t->wa, t->wd, t->wa2, t->wd2, t->ev ? " EV" : "");
            if (i_run || i_kill || i_disp) printf("T %ld j%ld run %d x %d kill %d disp %d cond %d hold %d\n", clocks, jid, i_run, i_x, i_kill, i_disp, cond, hold);
            if (ow || push) printf("T %ld j%ld ow %d %d %08x push %d\n", clocks, jid, ow, owk, owd, push);
        }
        // ------------------------------------------------ the edge
        t->clk = 1; t->eval(); t->clk = 0; clocks++;
        qa = rd_v ? rf[rd_a] : (u32)rnd();
        if (ow) o[owk] = owd;
        if (po_v && prdy) po_v = false;
        if (push) { if (po_v) err("a push over a waiting record"); po_v = true; po_t = ptype; }
        if (m_v) {
            rf[m_w.a & 2047] = m_w.d;
            switch (m_w.a) { case 0x0DD: wb = m_w.d >> 1 & 1; break; case 0x167: vp.v0 = m_w.d; break; case 0x169: vp.v4 = m_w.d; break; case 0x0D6: texpal = m_w.d; break; case 0x0E2: trt = m_w.d; break; case 0x0E3: tra = m_w.d; break; default: break; }
        }
        if (zd_at == 1) { zdl = zd_new; stj = 0; if (p0run) zd_inp0 = true; nzd++; }
        if (zd_at) zd_at--; else if (rn(3000) == 0) { zd_at = 1 + rn(3); zd_new = rn(2) ? rn(32768) : 0x7FFF >> rn(16); }
        // the microcode's pipeline
        if (i_run && !cond) {                                                 // a wait's end
            if (i_x) { mq.pop_front(); for (Rec& r : recs) want.push_back(r); p0run = false; }
            else if (!mq.empty() && mq.front().k == 3) { mq.pop_front(); if (!key_v) err("phase 0 done without its key"); p0run = false; if (zd_inp0) for (size_t k = cs; k < list.size(); k++) V[list[k]].r.gtu = true; }
        }
        if (i_run && !i_x && !p0run) { /* the request: phase 0 begins */ }
        m_v = o_v; m_w = o_w; m_ev = o_ev; o_v = i_we; o_w = i_op; o_ev = i_ev;
        // the front
        f_v = false;
        if (clocks > 8 && !fq.empty() && !hold && !(m_v && (m_w.a >> 9) == 1) && gap == 0) { f_v = true; f_w = fq.front(); fq.pop_front(); if (f_w.ev) { nvtx++; gap = rn(pace * 4 + 1); } }
        else if (gap) gap--;
        if (stall_po) stall_po--; else if (rn(60) == 0) stall_po = rn(4) ? rn(6) : rn(200);
        if (stall_wf) stall_wf--; else if (rn(8) == 0) stall_wf = rn(5);
        if (rn(20000) == 0) pace = rn(3) ? 1 + rn(12) : 0;
        // ------------------------------------------------ the stream: vertices of the next polygon as groups are free
        if (!have && pid < np && !stop_wait) { nxt = newpoly(); have = true; nvi = 0; if (nxt.stop) stop_wait = true; release(jobs_done); }
        if (have && stop_wait && tok.empty() && !job && mq.empty() && fq.empty() && !f_v && !o_v && !m_v && !hold) {
            // a stop: viewport, POLYGON_ATTR's depth mode, palette base, or a vertex of the microcode's own
            nstop++; stop_wait = false; stop_run = true;
            if (rn(2)) {
                u32 x0 = rn(256), y0 = rn(256), x1 = rn(256), y1 = rn(256);
                if (rn(2)) { x0 = 0; y0 = 0; x1 = 255; y1 = 191; }
                Vp n; u32 a1 = (191 - y0) & 255; n.v0 = x0; n.v3 = (191 - y1) & 255; n.v4 = (x1 - x0 + 1) & 511; n.v5 = (a1 - n.v3 + 1) & 255;
                mq.push_back({0, 0x167, n.v0}); mq.push_back({0, 0x169, n.v4}); mq.push_back({0, 0x168, (n.v3 + n.v5) & 255}); if (rn(2)) mq.push_back({1, 0, 0}); mq.push_back({0, 0x16A, (u32)-(s32)n.v5});
                vp = n; rvm = true; stj = 0;
            }
            // (a new depth mode soon after a viewport write: the strip's pair is not reused, the one case the unit does not serve)
            if (rn(3) == 0) { mq.push_back({0, 0x0DD, (u32)rn(2) << 1 | rn(2)}); stj = 0; if (rvm) lastculled = true; }
            if (rn(3) == 0) mq.push_back({0, 0x0D6, (u32)rn(8192)});
            if (rn(3) == 0) { mq.push_back({0, 0x0D3, (u32)rnd()}); mq.push_back({0, 0x0D4, (u32)rnd()}); }
            if (rn(4) == 0) { mq.push_back({0, 0x0E2, rn(2)}); mq.push_back({0, 0x0E3, rn(2)}); }
            for (int k = 0; k < 4; k++) mq.push_back({1, 0, 0});
            if (rn(3) == 0 && nvi < nxt.nv.size()) {                          // the microcode's vertex takes a group as the front's do
                int g = -1; for (int k = 0; k < 8; k++) if (!busy_g[k]) g = k;
                if (g >= 0) { Vtx& v = V[nxt.nv[nvi]]; v.g = g; busy_g[g] = true; own_g[g] = nxt.nv[nvi]; pushv(v, nxt.nv[nvi], true); nvi++; }
                for (int k = 0; k < 4; k++) mq.push_back({1, 0, 0});
            }
        }
        if (stop_run && mq.empty() && !o_v && !m_v) stop_run = false;
        if (have && !stop_wait && !stop_run) {
            while (nvi < nxt.nv.size() && fq.size() < 12) {
                int g = -1, o0 = rn(8); for (int k = 0; k < 8; k++) if (!busy_g[(k + o0) & 7]) g = (k + o0) & 7;
                if (g < 0) break;
                Vtx& v = V[nxt.nv[nvi]]; v.g = g; busy_g[g] = true; own_g[g] = nxt.nv[nvi]; pushv(v, nxt.nv[nvi], false); nvi++;
            }
            if (nvi == nxt.nv.size() && fq.empty() && !f_v && tok.size() < 4) { tok.push_back(nxt); have = false; }
        }
        // ------------------------------------------------ the microcode's job
        if (!job && !tok.empty() && mq.empty() && !o_v && !m_v && !stop_run) {
            job = true; cur = tok.front(); tok.pop_front(); phase = 0; again = 0;
            cur.cs = cur.strip && !lastculled && cur.e.size() > (size_t)cur.nv.size() && cur.nv.size() < cur.e.size() ? 2 : 0;
            for (u32 k = rn(6); k; k--) mq.push_back({1, 0, 0});
            build(cur); phase = 1;
        } else if (job && mq.empty()) switch (phase) {
            case 1: // the request (the last list words may still be on their way: can is low, the unit remembers it)
                if (rn(2)) { mq.push_back({2, 0, 0}); for (u32 k = rn(40); k; k--) mq.push_back({1, 0, 0}); phase = 2; }
                else phase = 3;
                break;
            case 2: case 3: {
                willkill = rn(10) == 0;
                if (willkill) { mq.push_back({4, 0, 0}); mq.push_back({1, 0, 0}); mq.push_back({1, 0, 0}); nkill++; phase = 4; } else { mq.push_back({3, 0, 0}); phase = 5; }
                break; }
            case 4: // dropped: the polygon ends, or comes again clipped (its clip vertices in groups 8-31)
                if (rn(2) || again) { phase = 7; lastculled = true; break; }
                again = 1; nclip++;
                {
                    Poly c; c.strip = cur.strip; c.stop = 0; c.cs = cur.cs; int n = 3 + rn(8), pg = 8 + rn(4);
                    for (int k = 0; k < n; k++) {
                        if (k < (int)cur.e.size() && (k < cur.cs || rn(2))) { c.e.push_back(cur.e[k]); continue; }
                        Vtx v = vrnd(&V[cur.e[rn(cur.e.size())]]); v.g = pg; pg += 1 + rn(2); if (pg > 31) pg = 31;
                        int i = addv(v); c.e.push_back(i); pushv(V[i], i, true);
                        if (rn(4) == 0) mq.push_back({1, 0, 0});
                    }
                    // (two vertices never share a pool group within a list)
                    build(c); phase = 1;
                }
                break;
            case 5: // the key is there; the polygon goes on, or is dropped after all
                for (u32 k = 2 + rn(12); k; k--) mq.push_back({1, 0, 0});
                phase = 6; break;
            case 6:
                if (rn(12) == 0) { mq.push_back({4, 0, 0}); lastculled = true; } else { mq.push_back({5, 0, 0}); lastculled = again; }
                phase = 7; break;
            case 7:
                for (u32 k = 2 + rn(14); k; k--) mq.push_back({1, 0, 0});
                if (rn(5) == 0) mq.push_back({0, 0x200u | rn(6) << 4 | 4u | rn(3), (u32)rn(32) << 12 | 0xFFF});     // (SGQB's words: nobody's vertex)
                mq.push_back({1, 0, 0}); mq.push_back({1, 0, 0});               // (the microcode's are long before its DISP)
                mq.push_back({6, 0, 0}); phase = 8; break;
            default: job = false; jobs_done++; jid = jobs_done; release(jobs_done);
        }
        // phase 0's request reaches the unit: what it must give
        if (job && (phase == 2 || phase == 5 || phase == 3) && !p0run && !mq.empty() && (mq.front().k == 2 || mq.front().k == 3)) { expect(); p0run = true; key_v = false; zd_inp0 = zd_at != 0; }
        if (p0run && zd_at) zd_inp0 = true;
        if (!mq.empty() && mq.front().k == 4) p0run = false;
        static long lp = -1; static long lc = 0; if (jobs_done != lp) { lp = jobs_done; lc = clocks; } else if (clocks - lc > 20000) { err("no progress"); printf("phase %d mq %zu fq %zu tok %zu job %d hold %d cond %d have %d nvi %zu stop %d want %zu\n", phase, mq.size(), fq.size(), tok.size(), job, hold, cond, have, nvi, stop_wait, want.size()); break; }
        if (bad > 50) break;
    }
    printf("%ld polygons, %ld vertices, %ld records, %ld keys in %ld clocks; %ld clipped lists, %ld strip polygons, %ld dropped, %ld stops, %ld DISP_1DOT_DEPTH writes: %s (%ld errors)\n",
           jobs_done + 1, nvtx, nrec, nkey, clocks, nclip, nstr, nkill, nstop, nzd, bad ? "FAIL" : "SAME", bad);
    if (FD) printf("%ld divisions (%ld of them 2^31), a quotient seen %.1f clocks after its operands on average\n", dv.n, dv.eq, dv.n ? (double)dv.lat / dv.n : 0);
    (void)nsame; (void)idle; (void)strip_cull; (void)facing;
    return bad != 0;
}
