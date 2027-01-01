// Geometry engine test bench (docs/geometry-engine.md): rtl/gpu3d/gpu3d_geom.sv
// in Verilator against melonDS's own GPU3D (the census build of melonDS).
//
//   tb_geom --trace gx.bin [--frames N] [--dump DIR]   census GX trace
//   tb_geom --synth N [--seed S]                         random command streams
//   tb_geom --timing N [--seed S]                        GXSTAT per system cycle against GPU3D::Run
//   tb_geom --gxcost                                     single-command costs (GXSTAT busy) against the DS (hwref run 3)
//
// Trace and synth modes feed the same FIFO entries to both; melonDS executes
// them back to back (GPU3D::ExecuteCommand), the RTL as fast as its FIFO
// accepts. At every swap the sorted polygon list (RenderPolygonRAM) is
// compared field by field with the RTL's polygon records in its render
// order, and the polygon/vertex counts before the swap. Synth mode also
// compares the register-file reads (clip matrix, vector matrix, POS_TEST,
// VEC_TEST, BOX_TEST) after the test commands.
//
// Timing mode (run_timing) writes random frames to both, steps melonDS's
// GPU3D::Run one system cycle per tick and compares GXSTAT every cycle.
#include <array>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <algorithm>
#include <map>
#include <memory>
#include <random>
#include <string>
#include <vector>

#include "Vgpu3d_geom.h"
#include "ucode.h"
#include "Vgpu3d_geom___024root.h"
#include "verilated.h"

#include "NDS.h"
#include "GPU.h"
#include "GPU3D.h"

// GEOM_USORT: the sort in the engine's microcode (gpu3d_geom USORT), no gpu3d_gxsort
#if GEOM_USORT
#define SORT_ST(r) 0
#define SORT_K(r) 0
#if GEOM_FF
#define UCODE_LABELS "build/geom/ucode_uf.labels"
#else
#define UCODE_LABELS "build/geom/ucode_us.labels"
#endif
#else
#define SORT_ST(r) (r)->gpu3d_geom__DOT__g_sort__DOT__u_sort__DOT__st
#define SORT_K(r) (r)->gpu3d_geom__DOT__g_sort__DOT__u_sort__DOT__k
#define UCODE_LABELS "build/geom/ucode.labels"
#endif

// gpu3d_gxfront's entry RAM (under g_ent, or g_spill with GEOM_SPILL)
#if GEOM_SPILL
#define UENT(x) gpu3d_geom__DOT__u_front__DOT__g_spill__DOT__u_ent__DOT__##x
#else
#define UENT(x) gpu3d_geom__DOT__u_front__DOT__g_ent__DOT__u_ent__DOT__##x
#endif
using namespace melonDS;
#include "../../sw/savestate/gxwords.h"      // (the save states' program's own rules)

// The DS takes SWAP_BUFFERS' parameter for the commands after it: the list a swap ends is sorted as the swap before it said (bit 0,
// manual sort; R209, cap3d `shadow` v1 against v3). melonDS sorts with the swap's own: here it gets the old bit for its sort.
// --swsold: melonDS as it is (the engine's image with GX_SWS_OLD). The counts say how many lists the rule orders differently
static bool g_swsold = false;
static u64 g_sws_change = 0, g_sws_order = 0;
static u32 g_sws_prev = 0;                 // (the last swap's parameter: 0 for a new machine)
// --fill N: Fill Screen (gpu3d_gxeng FILL; the reference: tools/melonds-census/fill3d.patch, which takes g_fill_opt at a swap as the engine does):
// 0 off, 1 on, 2 on or off at random before each swap. --ssload: a state made with N 1: on, 0: off, loaded with the other
__attribute__((weak)) int g_fill_opt;       // (not weak in a reference that has the rule)
static int g_fill = 0;
// --fills N: the same for Fill + Stretch (gpu3d_gxeng F230S; its reference: tools/melonds-census/fill-stretch.patch on fill230.patch)
__attribute__((weak)) int g_fills_opt;
static int g_fills = 0;
static bool g_fillss = false;
static bool g_fillmid = false;             // --fillmid: between two swaps the engine is shown the opposite of both settings; it must not look
static u32 g_fseed = 77;
static u64 g_fill_n[2] = {};
static int fill_next()
{
    g_fseed = g_fseed * 1103515245u + 12345u;
    const int f = g_fill == 2 ? g_fseed >> 16 & 1 : g_fill;
    g_fill_n[f]++; g_fill_opt = f; return f;
}
static int fills_next() { const int f = g_fills == 2 ? g_fseed >> 21 & 1 : g_fills; g_fills_opt = f; return f; }
static void ds_vblank(GPU3D* g)
{
    u32& prev = g_sws_prev;
    const u32 now = g->FlushAttributes;
    if (!g->FlushRequest) { g->VBlank(); return; }
    if (!g_swsold) g->FlushAttributes = (now & ~1u) | (prev & 1);
    g->VBlank();
    g->FlushAttributes = now;
    if (g->FlushRequest) return;                // (not taken: the engine off)
    if ((now ^ prev) & 1)
    {
        g_sws_change++;
        std::vector<Polygon*> v[2];
        for (int m = 0; m < 2; m++)
        {
            v[m].assign(g->RenderPolygonRAM.begin(), g->RenderPolygonRAM.begin() + g->RenderNumPolygons);
            std::sort(v[m].begin(), v[m].end());                                            // (by index: one array)
            auto mid = std::stable_partition(v[m].begin(), v[m].end(), [](Polygon* p) { return !p->Translucent; });
            std::stable_sort(v[m].begin(), m ? mid : v[m].end(), [](Polygon* a, Polygon* b) { return a->SortKey < b->SortKey; });
        }
        g_sws_order += v[0] != v[1];
    }
    prev = now;
}

namespace
{
bool g_order_dump = false;
extern bool g_prof;
u64 g_rfw = 0;
int g_prof_from = 0, g_prof_to = 1 << 30, g_cur_frame = 0;
bool g_fstat = false;
FILE* g_podump = nullptr;         // --podump FILE: every polygon record (header, beats) and sort output in order, no cycles
u64 g_async_reads = 0;          // trace R records served (run_trace)
int g_postall = 0, g_popct = 0;  // --postall N P (Rtl::cycle)
bool g_pofin = false;           // --pofin: the store refuses a background header through its step 2, takes it at step 3 (Rtl::cycle)

u64 g_div_hist[100][128];
extern std::vector<u64> g_prof_hist;
extern u64 g_cmd_n[64], g_cmd_cyc[64];
extern std::string g_pct, g_clog;
extern bool g_luprof; extern u64 g_lu_n[2], g_lu_c[2][8], g_lu_nl[5], g_lu_nlc[5], g_lu_hist[400];
unsigned long long g_tr_from = ~0ull, g_tr_to = 0;

const u8 kNumParams[256] = {
    0, 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
    1, 0, 1, 1, 1, 0, 16, 12, 16, 12, 9, 3, 3, 0, 0, 0,
    1, 1, 1, 2, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0,
    1, 1, 1, 1, 32, 0,0,0,0,0,0,0,0,0,0,0,
    1, 0, 0,0,0,0,0,0,0,0,0,0,0,0,0,0,
    1, 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
    1, 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
    3, 2, 1, 0,0,0,0,0,0,0,0,0,0,0,0,0,
};

#if defined(GEOM_CHEAP) && GEOM_CHEAP
#define GEOM_CHEAP_ON 1
#else
#define GEOM_CHEAP_ON 0
#endif
struct Entry { u8 cmd; u32 param; };

// ------------------------------------------------------------------ RTL
#ifdef GEOM_LFU                          // gpu3d_gxeng LFU: gpu3d_gxfin's branch
#define FU_BUSY_ gpu3d_geom__DOT__u_eng__DOT__g_fin__DOT__fu_busy
#else
#define FU_BUSY_ gpu3d_geom__DOT__u_eng__DOT__g_fu__DOT__fu_busy
#endif
struct Rtl
{
    std::unique_ptr<Vgpu3d_geom> m;
    u64 cyc = 0;
    // polygon records of the frame being built, by index
    struct Rec { u32 h[4]; std::vector<std::array<u32, 4>> v; };
    std::map<int, Rec> recs;
    int cur = -1;
    std::vector<int> order = std::vector<int>(2048, -1);            // render position -> polygon index
    bool swapped = false, ovf = false;
    int so_n = 0;
    u64 sort_t0 = 0;
    std::vector<u64> sort_clk;     // clocks from the sort's start (the swap) to so_done, per swap
    u64 stall_cycles = 0, wait_cycles = 0, n_sub = 0, n_oc = 0, lost = 0, eq_bad = 0;
    std::vector<u32> msub;
    std::vector<Entry> fed;
    u64 n_exec = 0, bad_hd = 0, n_pop = 0, dbg_from = ~0ull, dbg_to = 0;

    ~Rtl()
    {
        m->final();
        if (pk_n) printf("PKREAD %llu reads, mean %llu, longest %llu clocks (%08X)\n", (unsigned long long)pk_n, (unsigned long long)(pk_sum / pk_n), (unsigned long long)pk_max, pk_at);
    }             // (the RTL's own counts, printed at the end)
    Rtl()
    {
        m = std::make_unique<Vgpu3d_geom>();
        m->rst = 1; m->geom_en = 1; m->po_ready = 1;
        for (int i = 0; i < 8; i++) cycle();
        m->rst = 0;
        // reset microcode clears the register file
        for (int i = 0; i < 4000; i++) cycle();
    }
    // --poready P: the store refuses a record (po_ready low) P% of the clocks, as the system's store does while
    // its memory is busy
    int po_busy = 0;
    int po_stall = 0, po_pct = 0, po_hold = 0;
    u32 hseed = 11;
    u32 pseed = 7;
    int box_sum = 0;                     // --boxtime: the sums the engine handed to the timing model, and when
    u64 box_at = 0;
    u64 last_po = 0;                     // the clock of the last polygon's header
    u32 vb_per = 0;                         // a VBlank every so many clocks (--ssload)
    void cycle()
    {
        const bool vb_own = vb_per && cyc % vb_per == 0;
        if (vb_own) m->vblank = 1;
        cycle1();
        if (vb_own) m->vblank = 0;
    }
    void cycle1()
    {
        if (m->rootp->gpu3d_geom__DOT__box_end) { box_sum += m->rootp->gpu3d_geom__DOT__box_cyc + 4; box_at = cyc; }
        m->tick = cyc & 1;
        if (po_busy) { pseed = pseed * 1103515245u + 12345u; m->po_ready = (int)((pseed >> 16) % 100) >= po_busy; }
        // --postall N P: after P% of the headers taken the store refuses every record for N to 2N clocks (its list build, a full queue)
        if (po_hold) { po_hold--; m->po_ready = 0; }
        else if (po_stall && !po_busy) m->po_ready = 1;
        // --pofin: in the finish unit's background header phase 1 (FU_BG), the store refuses through step 2 and takes at
        // step 3: a record still held at step 2 is taken between the two (gxfu's fin at step 3, GXFU_BG_FIN_MUT)
        if (g_pofin)
        {
            auto* r = m->rootp;
#ifdef GEOM_LFU                          // (gpu3d_gxfin: its header's four clocks)
            if (r->gpu3d_geom__DOT__u_eng__DOT__g_fin__DOT__u_fu__DOT__ph)
            {
                u32 st = r->gpu3d_geom__DOT__u_eng__DOT__g_fin__DOT__u_fu__DOT__rs;
                m->po_ready = st == 3;
            }
#else
            if (r->gpu3d_geom__DOT__u_eng__DOT__g_fu__DOT__u_fu__DOT__p1 && r->gpu3d_geom__DOT__u_eng__DOT__g_fu__DOT__u_fu__DOT__hdr &&
                r->gpu3d_geom__DOT__u_eng__DOT__g_fu__DOT__u_fu__DOT__bgm)
            {
                u32 st = r->gpu3d_geom__DOT__u_eng__DOT__g_fu__DOT__u_fu__DOT__s;
                if (st <= 2) m->po_ready = 0;
                else if (st == 3) m->po_ready = 1;
            }
#endif
        }
        m->clk = 0; m->clk_2x = 0;
        m->eval();
        // outputs valid in this cycle (transfers happen at the edge)
        if (po_stall && m->po_valid && m->po_ready && m->po_type == 0)
        {
            hseed = hseed * 1103515245u + 12345u;
            if ((int)((hseed >> 16) % 100) < po_pct) po_hold = po_stall + (int)((hseed >> 8) % (u32)po_stall);
        }
        if (m->po_valid && m->po_ready)
        {
            if (g_podump)
            {
                fprintf(g_podump, "%c %03x", m->po_type == 0 ? 'H' : 'V', m->po_type == 0 ? (unsigned)m->po_index : 0u);
                for (int i = 0; i < 4; i++) fprintf(g_podump, " %08x", (unsigned)m->po_data[i]);
                fputc('\n', g_podump);
            }
            if (m->po_type == 0)
            {
                last_po = cyc;
                cur = m->po_index;
                Rec& r = recs[cur];
                r.v.clear();
                for (int i = 0; i < 4; i++) r.h[i] = m->po_data[i];
            }
            else if (cur >= 0)
            {
                std::array<u32, 4> b;
                for (int i = 0; i < 4; i++) b[i] = m->po_data[i];
                recs[cur].v.push_back(b);
            }
        }
        if (g_rfw && cyc < g_rfw)
        {
            auto* r = m->rootp;
            if (r->gpu3d_geom__DOT__u_eng__DOT__we_m)
                printf("W %llu upc %03x [%03x] = %08x\n", (unsigned long long)cyc, r->gpu3d_geom__DOT__u_eng__DOT__upc,
                       r->gpu3d_geom__DOT__u_eng__DOT__wa_m, r->gpu3d_geom__DOT__u_eng__DOT__R);
            if (r->gpu3d_geom__DOT__u_eng__DOT__pop)
                printf("POP %llu %02x %08x\n", (unsigned long long)cyc, (u32)(r->UENT(rdata) >> 32),
                       (u32)r->UENT(rdata));
        }
        if (g_prof && g_cur_frame >= g_prof_from && g_cur_frame < g_prof_to)
        {
            static u64 dstart = 0; static int dqb = 0; static bool dbusy = false;
            auto* r = m->rootp;
            bool b = r->gpu3d_geom__DOT__u_eng__DOT__div_busy;
            if (b && !dbusy) { dstart = cyc; dqb = r->gpu3d_geom__DOT__u_eng__DOT__u_div__DOT__dbg_cnt; }
            if (!b && dbusy) { g_div_hist[std::min<u64>(cyc - dstart, 99)][dqb & 127]++; }
            dbusy = b;
            u32 pc = m->rootp->gpu3d_geom__DOT__u_eng__DOT__upc;
            if (g_prof_hist.empty()) g_prof_hist.resize(4096);
            g_prof_hist[m->dbg_idle ? 4095 : pc]++;
            // --luprof (engine31 step 2): the lighting unit's clocks a NORMAL by kind: S_DLY, S_NT, S_LT (compute),
            // S_FIN's drain, its writes, its write waits (the engine writes in M), its held writes (an unconfirmed
            // speculative start); per busy interval, with the enabled lights
#ifdef GEOM_LUPROF   // (the states of gpu3d_gxlight: a build with LU2X 0)
            if (g_luprof)
            {
                auto* lr = r;
                u32 st = lr->gpu3d_geom__DOT__u_eng__DOT__g_lu__DOT__u_light__DOT__st;
                u32 cn = lr->gpu3d_geom__DOT__u_eng__DOT__g_lu__DOT__u_light__DOT__cnt;
                u32 wn = lr->gpu3d_geom__DOT__u_eng__DOT__g_lu__DOT__u_light__DOT__wn;
                bool hold = lr->gpu3d_geom__DOT__u_eng__DOT__lu_spec;
                bool we = lr->gpu3d_geom__DOT__u_eng__DOT__we_m;
                static u64 cur[8]; static bool on = false; static u32 lm = 0;
                int k = -1;
                if (st == 1) k = 0;                                   // S_DLY
                else if (st == 2) k = 1;                              // S_NT
                else if (st == 3) k = 2;                              // S_LT
                else if (st == 4) k = cn < 2 ? 3 : wn >= 3 ? 3 : hold ? 6 : we ? 5 : 4;   // drain, write, wait, held
                if (k >= 0)
                {
                    if (!on) { on = true; for (int i = 0; i < 8; i++) cur[i] = 0; lm = lr->gpu3d_geom__DOT__u_eng__DOT__g_lu__DOT__u_light__DOT__lmask; }
                    cur[k]++;
                }
                else if (on)
                {
                    on = false; u64 t = 0; for (int i = 0; i < 7; i++) t += cur[i];
                    int b = t > 152 ? 1 : 0; int nl = __builtin_popcount(lm & 15);
                    g_lu_n[b]++; g_lu_nl[nl]++; g_lu_nlc[nl] += t;
                    for (int i = 0; i < 7; i++) g_lu_c[b][i] += cur[i];
                    if (t < 400) g_lu_hist[t]++;
                }
            }
#endif
            // --clog FILE (engine31 study): one u32 a clock: upc[10:0], idle 11, pop 12, the popped entry's handler
            // index [18:13], a parameter collect 19, fu_busy 20, we_m 21, rf_we 22, div_busy 23, v_opo 24,
            // po beat out 25, lu_busy 26, TC1 lane step 27, pu_done 28, scalar MAC op 29, fu_rd 30, po held 31
            static FILE* clog = g_clog.empty() ? nullptr : fopen(g_clog.c_str(), "wb");
            if (clog)
            {
                bool pp = r->gpu3d_geom__DOT__u_eng__DOT__pop;
                u32 tk = r->gpu3d_geom__DOT__u_eng__DOT__tx_k;
                u32 w = (pc & 0x7FF) | ((u32)(m->dbg_idle != 0) << 11) | ((u32)pp << 12) |
                        ((pp ? (u32)((r->UENT(rdata) >> 32) & 63) : 0u) << 13) |
                        ((u32)(pp && r->gpu3d_geom__DOT__u_eng__DOT__mp && !r->gpu3d_geom__DOT__u_eng__DOT__mp_last) << 19) |
                        ((u32)(r->FU_BUSY_ != 0) << 20) |
                        ((u32)(r->gpu3d_geom__DOT__u_eng__DOT__we_m != 0) << 21) |
                        ((u32)(r->gpu3d_geom__DOT__u_eng__DOT__rf_we != 0) << 22) |
                        ((u32)(r->gpu3d_geom__DOT__u_eng__DOT__div_busy != 0) << 23) |
                        ((u32)(r->gpu3d_geom__DOT__u_eng__DOT__v_opo != 0) << 24) |
                        ((u32)(m->po_valid && m->po_ready) << 25) |
                        ((u32)(r->gpu3d_geom__DOT__u_eng__DOT__lu_busy != 0) << 26) |
                        ((u32)(tk != 0 && tk <= 4) << 27) |
                        ((u32)(r->gpu3d_geom__DOT__u_eng__DOT__pu_done != 0) << 28) |
                        ((u32)(r->gpu3d_geom__DOT__u_eng__DOT__b_acc != 0) << 29) |
                        ((u32)(r->gpu3d_geom__DOT__u_eng__DOT__fu_rd != 0) << 30) |
                        ((u32)(m->po_valid && !m->po_ready) << 31);
                fwrite(&w, 4, 1, clog);
            }
            // --pct FILE: the busy cycles' {upc, xr1, xr2, xr3} as u16 (the engine-model study)
            static FILE* pct = g_pct.empty() ? nullptr : fopen(g_pct.c_str(), "wb");
            if (pct && !m->dbg_idle)
            {
                uint16_t w[4] = {(uint16_t)pc, (uint16_t)r->gpu3d_geom__DOT__u_eng__DOT__xr1,
                                 (uint16_t)r->gpu3d_geom__DOT__u_eng__DOT__xr2, (uint16_t)r->gpu3d_geom__DOT__u_eng__DOT__xr3};
                fwrite(w, 2, 4, pct);
            }
            // engine time per command: busy cycles go to the last command dispatched to its handler
            static int cur = -1;
            if (r->gpu3d_geom__DOT__u_eng__DOT__pop && (!r->gpu3d_geom__DOT__u_eng__DOT__mp || r->gpu3d_geom__DOT__u_eng__DOT__mp_last))
            {
                cur = (int)((r->UENT(rdata) >> 32) & 63);
                g_cmd_n[cur]++;
            }
            if (!m->dbg_idle && cur >= 0) g_cmd_cyc[cur]++;
        }
        if (cyc >= g_tr_from && cyc < g_tr_to)
        {
            u32 pc = m->rootp->gpu3d_geom__DOT__u_eng__DOT__upc;
            static std::map<u32, std::string> lab;
            if (lab.empty())
                if (FILE* f = fopen(UCODE_LABELS, "r"))
                {
                    char nm[128]; u32 a;
                    while (fscanf(f, "%u %127s", &a, nm) == 2) if (!lab.count(a)) lab[a] = nm;
                    fclose(f);
                }
            auto it = lab.upper_bound(pc);
            std::string nm = it == lab.begin() ? "?" : std::prev(it)->second;
            printf("T %llu upc %03x %s+%u R %08X\n", (unsigned long long)cyc, pc, nm.c_str(),
                   it == lab.begin() ? 0 : pc - std::prev(it)->first, m->rootp->gpu3d_geom__DOT__u_eng__DOT__R);
        }
        if (g_order_dump && m->rootp->gpu3d_geom__DOT__ks_we)
            printf("    KEY idx %u key %05X sort st %u\n", m->rootp->gpu3d_geom__DOT__ks_idx, m->rootp->gpu3d_geom__DOT__ks_key,
                   SORT_ST(m->rootp));
        if (m->so_we)
        {
            if (g_podump) fprintf(g_podump, "S %03x %03x\n", (unsigned)m->so_pos, (unsigned)m->so_idx);
            if ((int)order.size() <= m->so_pos) order.resize(m->so_pos + 1, -1);
            order[m->so_pos] = m->so_idx;
        }
        if (m->rootp->gpu3d_geom__DOT__sort_go) sort_t0 = cyc;
        if (m->so_done) { swapped = true; so_n = m->so_count; sort_clk.push_back(cyc - sort_t0); }
        if (m->ovf_set) ovf = true;
        if (m->dbg_stall) stall_cycles++;
        if (m->dbg_eq_bad && eq_bad++ < 3)
        {
            fprintf(stderr, "EQ: the reference front disagrees at cycle %llu\n", (unsigned long long)cyc);
#ifdef GEOM_EQ
            auto* r = m->rootp;
            fprintf(stderr, "  gxstat %08X/%08X mx %u/%u wait %u/%u stall %u/%u te %u/%u ds %u/%u edata %d tick %u\n",
                    r->gpu3d_geom__DOT__r_gxstat, r->gpu3d_geom__DOT__gxstat, r->gpu3d_geom__DOT__r_mx, r->gpu3d_geom__DOT__mx,
                    r->gpu3d_geom__DOT__r_wait, m->io_wait, r->gpu3d_geom__DOT__r_stall, r->gpu3d_geom__DOT__gx_stall,
                    r->gpu3d_geom__DOT__r_te, r->gpu3d_geom__DOT__test_exec, r->gpu3d_geom__DOT__r_ds, m->dbg_stall,
                    r->gpu3d_geom__DOT__r_e_code != r->gpu3d_geom__DOT__e_data, m->tick);
#endif
        }
        {
            auto* r = m->rootp;
            if (r->gpu3d_geom__DOT__u_front__DOT__do_exec) n_exec++;
            if (r->gpu3d_geom__DOT__u_front__DOT__do_exec && r->gpu3d_geom__DOT__u_front__DOT__x_sub) {
                n_sub++;
                msub.push_back(r->gpu3d_geom__DOT__u_front__DOT__mx);
            }
            if (r->gpu3d_geom__DOT__u_eng__DOT__pop) n_pop++;
            if (n_pop >= dbg_from && n_pop <= dbg_to)
                printf("E pops %llu upc %03x dp %u P %08x\n", (unsigned long long)n_pop,
                       r->gpu3d_geom__DOT__u_eng__DOT__upc, r->gpu3d_geom__DOT__u_eng__DOT__dp_r,
                       r->gpu3d_geom__DOT__u_eng__DOT__P);
            if (r->gpu3d_geom__DOT__oc_valid) {
                n_oc++;
                // (the cheap front takes no outcomes)
                if (!(GEOM_CHEAP_ON) && !((r->gpu3d_geom__DOT__u_front__DOT__tm >> 6) & 1) && lost++ < 5)
                    printf("outcome %llu lost at cycle %llu (model mx %u, engine dp %u, submissions %llu)\n",
                           (unsigned long long)n_oc, (unsigned long long)cyc, r->gpu3d_geom__DOT__u_front__DOT__mx,
                           r->gpu3d_geom__DOT__u_eng__DOT__dp_r, (unsigned long long)n_sub);
            }
        }
        // clk_2x (gpu3d_gxdiv P2X): its middle edge, then its edge with clk's
        m->clk_2x = 1; m->eval(); m->clk_2x = 0; m->eval();
        m->clk = 1; m->clk_2x = 1;
        m->eval();
        cyc++;
    }
    // --gap G: 0..G idle clocks after each write (the FIFO's writers are not flat out on the DS)
    int gap = 0;
    u32 gseed = 1, pkseed = 7, pk_at = 0; bool pk_swap = false; u64 pk_n = 0, pk_sum = 0, pk_max = 0, pk_vb = 0;
    void write(u32 addr, u32 val)
    {
        write1(addr, val);
        // GEOM_PKREAD=N: about every Nth write a read of the clip or vector matrix or a test result, whatever still waits (nds_fabric's parked
        // read, pk: how long the engine lets the ARM9 wait). Not behind a SWAP_BUFFERS: that read waits for the VBlank, which comes later here
        static const char* pe = getenv("GEOM_PKREAD"); static const int pkr = pe ? atoi(pe) : 0;
        if (pkr)
        {
            if (addr == 0x04000540) pk_swap = true;
            if (addr < 0x04000440) for (int k = 0; k < 4; k++) if (((val >> (8 * k)) & 0xFF) == 0x50) pk_swap = true;
            if (!m->dbg_flush && !pk_swap && ((pkseed = pkseed * 1103515245u + 12345u) >> 16) % (u32)pkr == 0)
            {
                static const u32 at[4] = { 0x04000640, 0x04000680, 0x04000620, 0x04000630 };
                u32 a = at[(pkseed >> 8) & 3]; u64 c0 = cyc; u32 v = read(a); u64 d = cyc - c0; pk_n++;
                static FILE* pl = getenv("GEOM_PKLOG") ? fopen(getenv("GEOM_PKLOG"), "w") : nullptr;      // (each such read: address, value, clocks)
                if (pl) fprintf(pl, "%08X %08X %llu\n", a, v, (unsigned long long)d);
                pk_sum += d; if (d > pk_max) { pk_max = d; pk_at = a; }
            }
        }
        if (gap) { gseed = gseed * 1103515245u + 12345u; for (u32 n = (gseed >> 16) % (u32)(gap + 1); n; n--) cycle(); }
    }
    void write1(u32 addr, u32 val)
    {
        m->io_req = 1; m->io_we = 1; m->io_be = 0xF;
        m->io_addr = (addr >> 2) & 0xFF; m->io_wdata = val;
        for (;;)
        {
            m->clk = 0; m->tick = cyc & 1; m->eval();
            bool wait = m->io_wait;
            cycle();
            if (!wait) break;
            wait_cycles++;
        }
        m->io_req = 0; m->io_we = 0;
    }
    u32 read(u32 addr)
    {
        m->io_req = 1; m->io_we = 0; m->io_be = 0xF; m->io_addr = (addr >> 2) & 0xFF;
        cycle();
        m->io_req = 0;
        for (int i = 0; i < 4000000; i++)
        {
            m->clk = 0; m->tick = cyc & 1; m->eval();
            if (m->io_ack) { u32 v = m->io_rdata; cycle(); return v; }
            if (pk_vb && cyc == pk_vb) { m->vblank = 1; cycle(); m->vblank = 0; continue; }
            cycle();
        }
        fprintf(stderr, "read %08X timed out after %llu reads\n", addr, (unsigned long long)pk_n);
        exit(3);
    }
    // --packed: each command through GXFIFO (0x04000400) as a packed word of its own, then its parameters,
    // as a display list's DMA sends them (the command ports otherwise)
    bool packed = false;
    int pk_left = 0;                        // parameters of the current packed command still to come
    static int nparams(u8 c)
    {
        switch (c)
        {
        case 0x11: case 0x15: case 0x41: return 0;
        case 0x16: case 0x18: return 16;
        case 0x17: case 0x19: return 12;
        case 0x1A: return 9;
        case 0x1B: case 0x1C: case 0x70: return 3;
        case 0x23: case 0x71: return 2;
        case 0x34: return 32;
        default: return 1;
        }
    }
    void entry(const Entry& e)
    {
        fed.push_back(e);
        if (packed && e.cmd >= 0x10 && e.cmd < 0x73)
        {
            if (pk_left == 0)
            {
                write(0x04000400, e.cmd);
                pk_left = nparams(e.cmd);
                if (pk_left == 0) return;
            }
            write(0x04000400, e.param);
            pk_left--;
            return;
        }
        if (e.cmd >= 0x10 && e.cmd < 0x73) write(0x04000440 + (e.cmd - 0x10) * 4, e.param);
        else write(0x04000400, e.cmd);       // a NOP / unknown command: one packed entry
    }
    bool wait_idle(u64 limit = 20000000)
    {
        for (u64 i = 0; i < limit; i++)
        {
            m->clk = 0; m->tick = cyc & 1; m->eval();
            auto* r = m->rootp;
            bool fe = r->gpu3d_geom__DOT__u_front__DOT__p == 0 && r->gpu3d_geom__DOT__u_front__DOT__f == 0 &&
                      r->gpu3d_geom__DOT__u_front__DOT__act == 0;
            if (m->dbg_idle && (fe || m->dbg_flush))
            {
                for (int k = 0; k < 8; k++) cycle();
                m->clk = 0; m->eval();
                if (m->dbg_idle) return true;
            }
            cycle();
        }
        return false;
    }
};

// ------------------------------------------------------------------ melonDS
struct Golden
{
    NDS* nds;
    GPU3D* g;
    Golden()
    {
        nds = new NDS(NDSArgs{});
        nds->Reset();
        g = &nds->GPU.GPU3D;
        g->SetEnabled(true, true);
    }
    void entry(const Entry& e)
    {
        decltype(g->CmdPIPE.Peek()) x {};
        x.Command = e.cmd;
        x.Param = e.param;
        g->CmdPIPE.Write(x);
        g->ExecuteCommand();
    }
};

// ------------------------------------------------------------------ compare
u32 bits(const u32* w, int lo, int n)
{
    u64 v = 0;
    for (int i = 0; i < n; i++) v |= (u64)((w[(lo + i) / 32] >> ((lo + i) % 32)) & 1) << i;
    return (u32)v;
}

bool g_prof = false;
std::string g_prof_dump, g_pct, g_clog;
bool g_luprof = false; u64 g_lu_n[2], g_lu_c[2][8], g_lu_nl[5], g_lu_nlc[5], g_lu_hist[400];
const char* g_dstime = nullptr;      // --dstime TRACE: the DS's time a flush (melonDS's exact command timing)      // --prof-dump FILE: executions per microinstruction address (4095: idle)
std::vector<u64> g_prof_hist;
u64 g_cmd_n[64], g_cmd_cyc[64];
void prof_report()
{
    if (!g_prof) return;
    if (g_luprof)
    {
        static const char* nm[7] = {"dly", "nt", "lt", "drain", "write", "wwait", "held"};
        for (int b = 0; b < 2; b++)
        {
            u64 t = 0; for (int i = 0; i < 7; i++) t += g_lu_c[b][i];
            printf("LUPROF %s: %llu NORMALs, %.1f clk each:", b ? ">152" : "<=152", (unsigned long long)g_lu_n[b], g_lu_n[b] ? (double)t / g_lu_n[b] : 0.0);
            for (int i = 0; i < 7; i++) printf(" %s %.1f", nm[i], g_lu_n[b] ? (double)g_lu_c[b][i] / g_lu_n[b] : 0.0);
            printf("\n");
        }
        for (int l = 0; l < 5; l++) if (g_lu_nl[l]) printf("LUPROF lights %d: %llu NORMALs, %.1f clk each\n", l, (unsigned long long)g_lu_nl[l], (double)g_lu_nlc[l] / g_lu_nl[l]);
        printf("LUPROF hist:"); for (int i = 0; i < 400; i++) if (g_lu_hist[i]) printf(" %d:%llu", i, (unsigned long long)g_lu_hist[i]); printf("\n");
    }
    if (!g_prof_dump.empty())
        if (FILE* f = fopen(g_prof_dump.c_str(), "w"))
        {
            for (u32 pc = 0; pc < g_prof_hist.size(); pc++) if (g_prof_hist[pc]) fprintf(f, "%u %llu\n", pc, (unsigned long long)g_prof_hist[pc]);
            fclose(f);
        }
    std::map<u32, std::string> lab;
    if (FILE* f = fopen(UCODE_LABELS, "r"))
    {
        char nm[128]; u32 a;
        while (fscanf(f, "%u %127s", &a, nm) == 2) if (!lab.count(a)) lab[a] = nm;
        fclose(f);
    }
    std::map<std::string, u64> by;
    u64 tot = 0;
    for (u32 pc = 0; pc < g_prof_hist.size(); pc++)
    {
        if (!g_prof_hist[pc]) continue;
        tot += g_prof_hist[pc];
        if (pc == 4095) { by["(idle)"] += g_prof_hist[pc]; continue; }
        auto it = lab.upper_bound(pc);
        by[it == lab.begin() ? "?" : std::prev(it)->second] += g_prof_hist[pc];
    }
    for (int len = 0; len < 100; len++)
        for (int q = 0; q < 128; q++)
            if (g_div_hist[len][q]) printf("  div bits %d: %d cycles x %llu\n", q, len, (unsigned long long)g_div_hist[len][q]);
    std::vector<std::pair<u64, std::string>> v;
    for (auto& [k, n] : by) v.push_back({n, k});
    std::sort(v.rbegin(), v.rend());
    for (auto& [n, k] : v) if (n * 200 >= tot) printf("  prof %-12s %12llu %5.1f%%\n", k.c_str(), (unsigned long long)n, 100.0 * n / tot);
    // engine cycles per command (by handler entry; the command codes of ucode.py HT)
    {
        static const int code[38] = {0x00, 0x10, 0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x18, 0x19, 0x1A, 0x1B, 0x1C,
                                     0x20, 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x29, 0x2A, 0x2B,
                                     0x30, 0x31, 0x32, 0x33, 0x34, 0x40, 0x41, 0x50, 0x60, 0x70, 0x71, 0x72};
        std::vector<std::pair<u64, int>> c;
        for (int i = 0; i < 38; i++) if (g_cmd_n[i]) c.push_back({g_cmd_cyc[i], i});
        std::sort(c.rbegin(), c.rend());
        for (auto& [cy, i] : c)
            printf("  cmd %02X %10llu x %8.1f cycles %5.1f%%\n", code[i], (unsigned long long)g_cmd_n[i],
                   (double)cy / g_cmd_n[i], 100.0 * cy / tot);
    }
    // how often a routine was entered: the execution count of its first instruction
    for (auto& [a, nm] : lab)
        if ((nm == "SUBP" || nm == "CULLOK" || nm == "PREJ" || nm == "DOCLIP" || nm == "CLIP" || nm == "NOCLIP") && a < g_prof_hist.size())
            printf("  entries %-8s %10llu\n", nm.c_str(), (unsigned long long)g_prof_hist[a]);
}
int g_fail_shown = 0;
u64 g_wide_colors = 0;
u64 g_wpast = 0;                     // drawn vertices outside their 24-bit W: a W of 4096.0 and more (melonDS cuts it; gpu3d_gxfin takes |x|, |y|, |z| <= W)

bool compare_frame(Golden& gd, Rtl& rtl, int frame, bool verbose)
{
    GPU3D& g = *gd.g;
    int n = g.RenderNumPolygons, wp = 0;
    bool ok = true;
    auto fail = [&](const char* what, int pos, long a, long b) {
        ok = false;
        if (g_fail_shown++ < 40)
            fprintf(stderr, "frame %d poly %d: %s melonDS %ld (%#lx) RTL %ld (%#lx)\n", frame, pos, what, a, a, b, b);
    };
    if (rtl.so_n != n) fail("count", -1, n, rtl.so_n);
    for (int i = 0; i < n && i < rtl.so_n; i++)
    {
        const Polygon* p = g.RenderPolygonRAM[i];
        if (i >= (int)rtl.order.size() || rtl.order[i] < 0 || !rtl.recs.count(rtl.order[i]))
        { fail("missing record", i, 0, i < (int)rtl.order.size() ? rtl.order[i] : -1); continue; }
        const Rtl::Rec& r = rtl.recs[rtl.order[i]];
        const u32* h = r.h;
        if (bits(h, 0, 32) != p->Attr) fail("Attr", i, p->Attr, bits(h, 0, 32));
        if (bits(h, 32, 32) != p->TexParam) fail("TexParam", i, p->TexParam, bits(h, 32, 32));
        if (bits(h, 64, 13) != p->TexPalette) fail("TexPalette", i, p->TexPalette, bits(h, 64, 13));
        if (bits(h, 77, 4) != p->NumVertices) { fail("NumVertices", i, p->NumVertices, bits(h, 77, 4)); continue; }
        if (bits(h, 81, 4) != p->VTop) fail("VTop", i, p->VTop, bits(h, 81, 4));
        if (bits(h, 85, 4) != p->VBottom) fail("VBottom", i, p->VBottom, bits(h, 85, 4));
        if (bits(h, 89, 8) != (u32)p->YTop) fail("YTop", i, p->YTop, bits(h, 89, 8));
        if (bits(h, 97, 8) != (u32)p->YBottom) fail("YBottom", i, p->YBottom, bits(h, 97, 8));
        if (bits(h, 105, 1) != p->FacingView) fail("FacingView", i, p->FacingView, bits(h, 105, 1));
        if (bits(h, 106, 1) != p->WBuffer) fail("WBuffer", i, p->WBuffer, bits(h, 106, 1));
        if (bits(h, 107, 1) != p->Degenerate) fail("Degenerate", i, p->Degenerate, bits(h, 107, 1));
        if (r.v.size() != p->NumVertices) { fail("vertex beats", i, p->NumVertices, r.v.size()); continue; }
        if (g_order_dump && i < 2)
            for (u32 j = 0; j < p->NumVertices; j++)
                printf("    poly %d v%u clipped %d pos %08X %08X %08X %08X color %08X %08X %08X\n", i, j, p->Vertices[j]->Clipped,
                       p->Vertices[j]->Position[0], p->Vertices[j]->Position[1], p->Vertices[j]->Position[2], p->Vertices[j]->Position[3],
                       p->Vertices[j]->Color[0], p->Vertices[j]->Color[1], p->Vertices[j]->Color[2]),
                printf("      tex %04X %04X final rgb %03X %03X %03X | RTL rgb %03X %03X %03X st %04X %04X\n",
                       (u16)p->Vertices[j]->TexCoords[0], (u16)p->Vertices[j]->TexCoords[1],
                       p->Vertices[j]->FinalColor[0], p->Vertices[j]->FinalColor[1], p->Vertices[j]->FinalColor[2],
                       bits(r.v[j].data(), 57, 9), bits(r.v[j].data(), 66, 9), bits(r.v[j].data(), 75, 9),
                       bits(r.v[j].data(), 84, 16), bits(r.v[j].data(), 100, 16));
        for (u32 j = 0; j < p->NumVertices; j++)
        {
            const Vertex* v = p->Vertices[j];
            const u32* b = r.v[j].data();
            for (int k = 0; k < 3; k++) if (std::abs((s64)v->Position[k]) > v->Position[3]) { wp++; break; }
            char what[64];
            auto chk = [&](const char* f, long a, long bv) { if (a != bv) { snprintf(what, sizeof what, "v%u %s", j, f); fail(what, i, a, bv); } };
            chk("x", v->FinalPosition[0], bits(b, 0, 9));
            chk("y", v->FinalPosition[1], bits(b, 9, 8));
            u32 fz = p->FinalZ[j];
            // VTXZ (env): the DS's Z-buffer depth in place of melonDS's (gpu3d_gxfin VTXZ), from the vertex's clip coordinates
            static const bool vtxz = getenv("VTXZ") != nullptr;
            if (vtxz && !p->WBuffer && v->Position[3] > 0)
            {
                s64 u = (((s64)std::abs((s64)v->Position[2])) << 17) / v->Position[3];
                u32 nz = (u32)((((v->Position[2] < 0 ? -u : u) + 0x20000) * 0x7FFF) >> 18) << 9;
                static u64 nv, nd; nv++; nd += nz != fz; fz = nz;
                static const int rep = atexit(+[] { printf("VTXZ: %llu Z-buffered vertices, %llu with another depth than melonDS's\n", (unsigned long long)nv, (unsigned long long)nd); }); (void)rep;
            }
            chk("z", fz, bits(b, 17, 24));
            if (verbose && g_fail_shown < 40 && (v->FinalPosition[1] != (s32)bits(b, 9, 8) || v->FinalPosition[0] != (s32)bits(b, 0, 9)))
                fprintf(stderr, "    v%u clipped %d x %d y %d (RTL %u, %u) clip space %d %d %d %d, polygon of %u, viewport %u,%u %ux%u\n", j, v->Clipped, v->FinalPosition[0], v->FinalPosition[1], bits(b, 0, 9), bits(b, 9, 8),
                        v->Position[0], v->Position[1], v->Position[2], v->Position[3], p->NumVertices, g.Viewport[0], g.Viewport[3], g.Viewport[4], g.Viewport[5]);
            chk("w", p->FinalW[j], bits(b, 41, 16));
            // the record carries the 9 bits the rasterizer reads
            for (int c = 0; c < 3; c++)
                if ((u32)v->FinalColor[c] > 0x1FF) g_wide_colors++;
            chk("r", v->FinalColor[0] & 0x1FF, bits(b, 57, 9));
            chk("g", v->FinalColor[1] & 0x1FF, bits(b, 66, 9));
            chk("b", v->FinalColor[2] & 0x1FF, bits(b, 75, 9));
            chk("s", (u16)v->TexCoords[0], bits(b, 84, 16));
            chk("t", (u16)v->TexCoords[1], bits(b, 100, 16));
        }
    }
    if (!ok && g_order_dump)
        for (int i = 0; i < n && i < 40; i++)
        {
            const Polygon* p = g.RenderPolygonRAM[i];
            int ri = i < (int)rtl.order.size() ? rtl.order[i] : -1;
            const Rtl::Rec* r = (ri >= 0 && rtl.recs.count(ri)) ? &rtl.recs[ri] : nullptr;
            printf("  %2d melonDS key %05X attr %08X tp %08X | RTL idx %d key %05X attr %08X tp %08X\n", i, p->SortKey, p->Attr, p->TexParam,
                   ri, r ? ((bits(r->h, 97, 8) << 8) | bits(r->h, 89, 8)) : 0, r ? r->h[0] : 0, r ? r->h[1] : 0);
        }
    g_wpast += wp;
    if (verbose || !ok) printf("frame %d: %d polygons %s%s\n", frame, n, ok ? "ok" : "DIFFER", wp ? " (a vertex with W past 24 bits)" : "");
    return ok;
}

// ------------------------------------------------------------------ trace mode
struct Trace
{
    std::vector<u8> d;
    size_t i = 0;
    bool load(const char* path)
    {
        FILE* f = fopen(path, "rb");
        if (!f) return false;
        fseek(f, 0, SEEK_END);
        d.resize(ftell(f));
        fseek(f, 0, SEEK_SET);
        bool ok = fread(d.data(), 1, d.size(), f) == d.size();
        fclose(f);
        return ok && d.size() >= 8 && !memcmp(d.data(), "NDSGX001", 8);
    }
    template<typename T> T get() { T v; memcpy(&v, &d[i], sizeof v); i += sizeof v; return v; }
};

// test results, read as a game does: wait for GXSTAT bit 0, then the registers
u64 g_tests = 0;
// POS_RESULT / VEC_RESULT against melonDS's; they stay until the next test, so they are read again at each frame's end (g_test_seen)
int g_test_seen = 0;
bool g_swords = false;                   // --swords: the words a save state reads, at each frame's end (and VIEWPORT's behind each)
u64 g_nvpw = 0;
u64 g_polycyc = 0;                      // clocks from each frame's start to its last polygon's header, all frames
bool test_results(Golden& gd, Rtl& rtl, u8 cmd, u64 at)
{
    GPU3D& g = *gd.g;
    bool ok = true;
    if (cmd == 0x71)
        for (int k = 0; k < 4; k++)
        {
            u32 v = rtl.read(0x04000620 + 4 * k);
            if (v != (u32)g.PosTestResult[k])
            { ok = false; fprintf(stderr, "entry %llu: POS_TEST[%d] melonDS %08X RTL %08X\n", (unsigned long long)at, k, g.PosTestResult[k], v); }
        }
    if (cmd == 0x72)
    {
        u32 a = rtl.read(0x04000630), b = rtl.read(0x04000634);
        u32 ea = (u16)g.VecTestResult[0] | ((u32)(u16)g.VecTestResult[1] << 16), eb = (u16)g.VecTestResult[2];
        if (a != ea || (b & 0xFFFF) != eb)
        { ok = false; fprintf(stderr, "entry %llu: VEC_TEST melonDS %08X %04X RTL %08X %04X\n", (unsigned long long)at, ea, eb, a, b & 0xFFFF); }
    }
    return ok;
}

bool check_tests(Golden& gd, Rtl& rtl, u8 cmd, u64 at)
{
    GPU3D& g = *gd.g;
    u32 st;
    if (g.GXStat & 1)
    {
        // melonDS's test count is stuck (a parameter taken by another command): wait for the engine
        if (!rtl.wait_idle()) { fprintf(stderr, "entry %llu: not idle\n", (unsigned long long)at); return false; }
        st = rtl.read(0x04000600);
    }
    else
        for (int i = 0; (st = rtl.read(0x04000600)) & 1; i++)
            if (i > 100000) { fprintf(stderr, "entry %llu: test never finished\n", (unsigned long long)at); return false; }
    bool ok = true;
    g_tests++;
    if (cmd == 0x70 && ((st >> 1) & 1) != ((g.GXStat >> 1) & 1))
    {
        ok = false;
        fprintf(stderr, "entry %llu: BOX_TEST melonDS %u RTL %u\n", (unsigned long long)at, (g.GXStat >> 1) & 1, (st >> 1) & 1);
    }
    if (!test_results(gd, rtl, cmd, at)) ok = false;
    g_test_seen |= cmd == 0x71 ? 1 : cmd == 0x72 ? 2 : 0;
    return ok;
}

// a word of the register file, as a save state's program reads it
u32 ss_word(Rtl& rtl, u32 a)
{
    u32 s = (a - 0x278 + 25) & 0x7FF;
    rtl.m->ss_gxpage = s >> 4; u32 v = rtl.read(0x04000640 + 4 * (s & 15)); rtl.m->ss_gxpage = 0;
    return v;
}

// the VIEWPORT a load would send for the words the last one left, by the program's own rule
bool check_viewport(Rtl& rtl, u32 param, u64 at)
{
    if (!rtl.wait_idle()) { fprintf(stderr, "entry %llu: not idle\n", (unsigned long long)at); return false; }
    u32 w[4];
    for (int k = 0; k < 4; k++) w[k] = ss_word(rtl, 0x167 + k);
    u32 v = gxw_viewport(w);
    g_nvpw++;
    if (v == param) return true;
    fprintf(stderr, "entry %llu: save state VIEWPORT %08X, a load's %08X (words %X %X %X %X)\n", (unsigned long long)at, param, v, w[0], w[1], w[2], w[3]);
    return false;
}

// the materials and lights a save state takes from the register file, read as sw/savestate/ss9.c reads and replays them
bool check_lights(Golden& gd, Rtl& rtl, int frame)
{
    GPU3D& g = *gd.g;
    bool ok = true;
    auto rf = [&](u32 a) { return ss_word(rtl, a); };
    auto c5 = [&](u32 a, u32 sh) { u32 v = 0; for (int k = 0; k < 3; k++) v |= (rf(a + k) >> sh & 31) << (5 * k); return v; };
    auto col = [](const u8* p) { return (u32)(p[0] & 31) | (p[1] & 31) << 5 | (p[2] & 31) << 10; };
    auto cmp = [&](const char* n, int k, u32 v, u32 e) { if (v != e) { ok = false; fprintf(stderr, "frame %d: save state %s %d melonDS %08X RTL %08X\n", frame, n, k, e, v); } };
    for (u32 l = 0; l < 4; l++)
    {
        for (u32 c = 0; c < 3; c++) cmp("light direction", 4 * l + c, rf(0x100 + 16 * l + c), (u32)(s32)g.LightDirection[l][c]);
        u32 w = rf(0x104 + 16 * l);
        cmp("light color", l, w >> 31 ? w & 0x7FFF : c5(0x104 + 16 * l, 0), col(g.LightColor[l]));
    }
    u32 d = rf(0x158), s = rf(0x15E);
    cmp("DIF_AMB", 0, d >> 31 ? d & 0x7FFF7FFF : c5(0x158, 0) | c5(0x15B, 9) << 16, col(g.MatDiffuse) | col(g.MatAmbient) << 16);
    cmp("SPE_EMI", 0, s >> 31 ? s & 0x7FFFFFFF : c5(0x15E, 0) | (rf(0x0E1) & 1) << 15 | c5(0x161, 0) << 16, col(g.MatSpecular) | (u32)g.UseShininessTable << 15 | col(g.MatEmission) << 16);
    return ok;
}

// every other word a load replays (sw/savestate/ss9.c gx_replay): the current matrices, the stacks with their pointer, the modes, attributes,
// the last swap's parameter and the shininess table
bool check_state(Golden& gd, Rtl& rtl, int frame)
{
    GPU3D& g = *gd.g;
    bool ok = true; int n = 0;
    auto cmp = [&](const char* t, u32 k, u32 a, u32 e) { u32 v = ss_word(rtl, a); if (v == e) return; ok = false;
        if (n++ < 12) fprintf(stderr, "frame %d: save state word %03X, %s %u melonDS %08X RTL %08X\n", frame, a, t, k, e, v); };
    auto mat = [&](const char* t, u32 a, const s32* m) { for (u32 k = 0; k < 16; k++) cmp(t, k, a + k, (u32)m[k]); };
    mat("projection matrix", 0x000, g.ProjMatrix); mat("position matrix", 0x010, g.PosMatrix);
    mat("vector matrix", 0x020, g.VecMatrix); mat("texture matrix", 0x030, g.TexMatrix);
    mat("projection stack", 0x0B0, g.ProjMatrixStack); mat("texture stack", 0x0C0, g.TexMatrixStack);
    for (u32 i = 0; i < 31; i++) { mat("position stack", 0x400 + 16 * i, g.PosMatrixStack[i]); mat("vector stack", 0x600 + 16 * i, g.VecMatrixStack[i]); }
    u32 sp = ss_word(rtl, 0x0D7) & 31, md = ss_word(rtl, 0x0D0) & 3;
    if (sp != (u32)(g.PosMatrixStackPointer & 31)) { ok = false; fprintf(stderr, "frame %d: save state stack pointer melonDS %d RTL %u\n", frame, g.PosMatrixStackPointer, sp); }
    if (md != g.MatrixMode) { ok = false; fprintf(stderr, "frame %d: save state matrix mode melonDS %u RTL %u\n", frame, g.MatrixMode, md); }
    cmp("POLYGON_ATTR", 0, 0x0D2, g.PolygonAttr); cmp("TEXIMAGE_PARAM", 0, 0x0D4, g.TexParam); cmp("PLTT_BASE", 0, 0x0D6, g.TexPalette);
    cmp("SWAP_BUFFERS", 0, 0x0DD, g.FlushAttributes);
    u32 st[128]; for (u32 i = 0; i < 128; i++) st[i] = ss_word(rtl, 0x180 + i);
    for (u32 i = 0; i < 32; i++)
    {
        const u8* b = &g.ShininessTable[4 * i]; u32 v = gxw_shin(st, i), e = b[0] | b[1] << 8 | b[2] << 16 | (u32)b[3] << 24;
        if (v != e) { ok = false; if (n++ < 12) fprintf(stderr, "frame %d: save state SHININESS %u melonDS %08X RTL %08X\n", frame, i, e, v); }
    }
    return ok;
}

bool check_matrices(Golden& gd, Rtl& rtl, int frame)
{
    GPU3D& g = *gd.g;
    bool ok = !g_swords || check_lights(gd, rtl, frame);
    if (g_swords && !check_state(gd, rtl, frame)) ok = false;
    for (int k = 0; k < 16; k++)
    {
        u32 v = rtl.read(0x04000640 + 4 * k);
        u32 e = g.Read32(0x04000640 + 4 * k);
        if (v != e) { ok = false; fprintf(stderr, "frame %d: clip[%d] melonDS %08X RTL %08X\n", frame, k, e, v); }
    }
    for (int k = 0; k < 9; k++)
    {
        u32 v = rtl.read(0x04000680 + 4 * k);
        u32 e = g.Read32(0x04000680 + 4 * k);
        if (v != e) { ok = false; fprintf(stderr, "frame %d: vec[%d] melonDS %08X RTL %08X\n", frame, k, e, v); }
    }
    return ok;
}

int g_debug = 0;
size_t g_plog_from = ~(size_t)0, g_plog_to = 0;
bool g_counts = false;
void dbg(Rtl& rtl, const char* tag)
{
    auto* r = rtl.m->rootp;
    u64 tm = r->gpu3d_geom__DOT__u_front__DOT__tm;
    printf("%s cyc %llu mx %u dp %u f %u p %u CC %d vp %d np %d pp %d vsc %d vsf %x pend %d/%d flush %u upc %03x busy %u\n",
           tag, (unsigned long long)rtl.cyc,
           r->gpu3d_geom__DOT__u_front__DOT__mx, r->gpu3d_geom__DOT__u_eng__DOT__dp_r,
           r->gpu3d_geom__DOT__u_front__DOT__f, r->gpu3d_geom__DOT__u_front__DOT__p,
           (int)(short)(tm >> 28), (int)(tm >> 25) & 7, (int)(tm >> 22) & 7, (int)(tm >> 16) & 63,
           (int)(tm >> 12) & 15, (int)(tm >> 7) & 31, (int)(tm >> 6) & 1, (int)tm & 63,
           r->gpu3d_geom__DOT__u_front__DOT__flush,
           r->gpu3d_geom__DOT__u_eng__DOT__upc, r->gpu3d_geom__DOT__u_front__DOT__busy);
}

bool g_lock = false;
int g_gap = 0;
u32 g_gseed = 1;
bool g_packed = false;
int g_mread = 0;
bool g_mpoll = false;
int g_pobusy = 0;
bool g_rwall = false;
u64 g_rwp_from = ~0ull, g_rwp_to = 0;
u64 g_from = ~0ull, g_to = 0;
int g_lockframe = 0;

// --rwlog FILE: the system's geometry register writes and reads in order ("GW off data", "GR off data", offsets from
// 0x04000400, as a p_rdlog sim prints them); each read is compared with the logged word. A flush waiting for VBlank
// gets one as soon as it is reached (the system's VBlank comes later; the order of the stream is what counts here)
int run_rwlog(const char* path)
{
    FILE* f = fopen(path, "r");
    if (!f) { fprintf(stderr, "cannot read %s\n", path); return 1; }
    Rtl rtl;
    char k[8];
    unsigned a, d;
    u64 n = 0, nr = 0, bad = 0;
    auto vb = [&]() { rtl.m->vblank = 1; rtl.cycle(); rtl.m->vblank = 0; };
    while (fscanf(f, "%7s %x %x", k, &a, &d) == 3)
    {
        n++;
        if (!strcmp(k, "GW"))
        {
            auto* m = rtl.m.get();
            m->io_req = 1; m->io_we = 1; m->io_be = 0xF; m->io_addr = ((0x04000400 + a) >> 2) & 0xFF; m->io_wdata = d;
            for (u64 w = 0;; w++)
            {
                m->clk = 0; m->tick = rtl.cyc & 1; m->eval();
                bool wait = m->io_wait;
                rtl.cycle();
                if (!wait) break;
                if (m->dbg_flush) vb();
                if (w > 50000000) { fprintf(stderr, "line %llu: write never taken\n", (unsigned long long)n); return 2; }
            }
            m->io_req = 0; m->io_we = 0;
            if (n >= g_rwp_from && n <= g_rwp_to)
            {
                if (!rtl.wait_idle()) { printf("line %llu: not idle\n", (unsigned long long)n); return 2; }
                printf("P %llu %03X %08X:", (unsigned long long)n, a, d);
                for (int j = 0; j < 16; j++) printf(" %08X", rtl.read(0x04000640 + 4 * j));
                printf(" |");
                for (int j = 0; j < 9; j++) printf(" %08X", rtl.read(0x04000680 + 4 * j));
                printf("\n");
            }
        }
        else
        {
            nr++;
            u32 v = rtl.read(0x04000400 + a);
            // a GXSTAT read the game saw not busy: poll as it does until bit 27 clears
            if ((a & 0x3FC) == 0x200 && !(d & (1u << 27)))
                for (int t = 0; (v & (1u << 27)) && t < 200000; t++) v = rtl.read(0x04000400 + a);
            if (g_rwall) printf("R %llu %03X %08X cyc %llu\n", (unsigned long long)n, a, v, (unsigned long long)rtl.cyc);
            if (v != d && (a & 0x3FC) != 0x200 && bad++ < 40 && !g_rwall)
                printf("line %llu: read %03X system %08X bench %08X\n", (unsigned long long)n, a, d, v);
        }
    }
    printf("%s: %llu lines, %llu reads, %llu differ (GXSTAT not compared)\n", path, (unsigned long long)n, (unsigned long long)nr, (unsigned long long)bad);
    return bad != 0;
}

int run_trace(const char* path, int max_frames, bool verbose)
{
    std::vector<u64> fcyc;
    std::vector<double> futil;
    Trace t;
    if (!t.load(path)) { fprintf(stderr, "cannot read %s\n", path); return 1; }
    t.i = 8;
    Golden gd;
    Rtl rtl;
    rtl.dbg_from = g_from; rtl.dbg_to = g_to;
    rtl.gap = g_gap; rtl.gseed = g_gseed; rtl.packed = g_packed;
    rtl.po_busy = g_pobusy; rtl.po_stall = g_postall; rtl.po_pct = g_popct;
    int frames = 0, bad = 0;
    u64 entries = 0;
    while (t.i < t.d.size())
    {
        u8 k = t.get<u8>();
        if (k == 'C')
        {
            Entry e;
            e.cmd = t.get<u8>();
            e.param = t.get<u32>();
            gd.entry(e);
            rtl.entry(e);
            entries++;
            if (e.cmd >= 0x70 && e.cmd <= 0x72 && gd.g->ExecParamCount == 0)
                if (!check_tests(gd, rtl, e.cmd, entries)) bad++;
            if (g_swords && e.cmd == 0x60 && gd.g->ExecParamCount == 0)
                if (!check_viewport(rtl, e.param, entries)) bad++;
            // --mread N: the clip and vector matrices read back (CLIPMTX_RESULT, VECMTX_RESULT) after every Nth
            // complete command, once the engine is idle, as a game reads them mid-frame
            if (g_mread && entries % g_mread == 0 && gd.g->ExecParamCount == 0 && e.cmd != 0x50)   // (SWAP_BUFFERS holds a read until VBlank)
            {
                // --mpoll: poll GXSTAT bit 27 as a game does (the DS timing model's busy), not the engine's idle: entries
                // the model executed can still wait in the engine's queue (on chip, in the gather or in the SDRAM spill),
                // and the read must not overtake them
                if (g_mpoll)
                {
                    u32 st = 0; int t = 0;
                    for (; ((st = rtl.read(0x04000600)) >> 27) & 1 && t < 200000; t++) {}
                    if (t >= 200000) { dbg(rtl, "busy"); fprintf(stderr, "GXSTAT %08X idle %d front gxstat %08X\n", st, (int)rtl.m->dbg_idle, (u32)rtl.m->rootp->gpu3d_geom__DOT__gxstat); fprintf(stderr, "entry %llu: GXSTAT stays busy\n", (unsigned long long)entries); return 2; }
                }
                else if (!rtl.wait_idle()) { fprintf(stderr, "entry %llu: RTL not idle\n", (unsigned long long)entries); return 2; }
                if (!check_matrices(gd, rtl, frames)) { bad++; if (bad < 20) fprintf(stderr, "  (entry %llu, cmd %02X)\n", (unsigned long long)entries, e.cmd); }
            }
            if (g_lock && e.cmd != 0x50)
            {
                auto* r = rtl.m->rootp;
                if (!rtl.wait_idle(200000)) { printf("entry %llu %02X: not idle\n", (unsigned long long)entries, e.cmd); dbg(rtl, "ni"); return 2; }
                bool pend = (r->gpu3d_geom__DOT__u_front__DOT__tm >> 6) & 1;
                if (pend || rtl.m->dbg_npoly != gd.g->NumPolygons || rtl.m->dbg_nvert != gd.g->NumVertices)
                {
                    printf("entry %llu %02X %08X: pend %d counts melonDS %u/%u RTL %u/%u\n", (unsigned long long)entries,
                           e.cmd, e.param, pend, gd.g->NumPolygons, gd.g->NumVertices, rtl.m->dbg_npoly, rtl.m->dbg_nvert);
                    dbg(rtl, "lk");
                    return 2;
                }
            }
            if (g_debug && entries <= (u64)g_debug) { printf("entry %02X %08X: ", e.cmd, e.param); dbg(rtl, ""); }
            // --polylog FROM TO: melonDS's polygons as entries in that byte range of the trace submit them
            if (t.i >= g_plog_from && t.i <= g_plog_to)
            {
                static u32 lp = 0, lv = 0;
                GPU3D& g = *gd.g;
                if (g.NumPolygons != lp || g.NumVertices != lv)
                {
                    printf("  @%zu %02X %08X: polys %u verts %u (+%d)", t.i - 6, e.cmd, e.param, g.NumPolygons, g.NumVertices,
                           (int)(g.NumVertices - lv));
                    if (g.NumPolygons > lp)
                    {
                        Polygon* q = &g.CurPolygonRAM[g.NumPolygons - 1];
                        Polygon* pq = g.NumPolygons >= 2 ? &g.CurPolygonRAM[g.NumPolygons - 2] : nullptr;
                        printf(" | n %u clipped ", q->NumVertices);
                        for (u32 k = 0; k < q->NumVertices; k++) printf("%d", q->Vertices[k]->Clipped ? 1 : 0);
                        int shared = 0;
                        if (pq) for (u32 k = 0; k < q->NumVertices; k++) for (u32 j = 0; j < pq->NumVertices; j++) shared += q->Vertices[k] == pq->Vertices[j];
                        printf(" shared-with-prev %d facing %d", shared, (int)q->FacingView);
                        for (u32 k = 0; k < q->NumVertices; k++)
                            printf(" (%d,%d,%d,%d)", q->Vertices[k]->Position[0], q->Vertices[k]->Position[1], q->Vertices[k]->Position[2], q->Vertices[k]->Position[3]);
                    }
                    printf("\n");
                }
                lp = g.NumPolygons; lv = g.NumVertices;
            }
        }
        else if (k == 'F')
        {
            u32 fframe = t.get<u32>(); t.get<u32>(); t.get<u32>(); t.get<u32>();
            u32 fattr = t.get<u32>();
            t.i += 1 + 64 + 16 + 4 + 4 + 32 + 4 + 4;
            // a trace that starts inside a frame may reach a flush without a
            // SWAP_BUFFERS: give both one with the traced attributes
            if (!gd.g->FlushRequest) { Entry sw{0x50, fattr}; gd.entry(sw); rtl.entry(sw); }
            // the RTL must reach the flush, then VBlank swaps both
            for (u64 w = 0; !rtl.m->dbg_flush; w++)
            {
                rtl.cycle();
                if (g_debug && w < 40) dbg(rtl, "wf");
                if (w > 50000000) {
                    fprintf(stderr, "frame %d: RTL never reached the flush (entries %llu)\n", frames, (unsigned long long)entries);
                    dbg(rtl, "stuck");
                    printf("model submissions %llu, engine outcomes %llu\n", (unsigned long long)rtl.n_sub, (unsigned long long)rtl.n_oc);
                    auto* r = rtl.m->rootp;
                    printf("pend %d stall %u ev %u\n", (int)((r->gpu3d_geom__DOT__u_front__DOT__tm >> 0) & 0), rtl.m->dbg_stall,
                           r->gpu3d_geom__DOT__u_eng__DOT__dp_r != r->gpu3d_geom__DOT__u_front__DOT__mx);
                    return 2;
                }
            }
            if (!rtl.wait_idle()) { fprintf(stderr, "frame %d: RTL not idle\n", frames); return 2; }
            if ((g_test_seen & 1) && !test_results(gd, rtl, 0x71, entries)) bad++;
            if ((g_test_seen & 2) && !test_results(gd, rtl, 0x72, entries)) bad++;
            if (rtl.m->dbg_npoly != gd.g->NumPolygons || rtl.m->dbg_nvert != gd.g->NumVertices)
            {
                bad++;
                fprintf(stderr, "frame %d: counts melonDS %u/%u RTL %u/%u\n", frames, gd.g->NumPolygons,
                        gd.g->NumVertices, rtl.m->dbg_npoly, rtl.m->dbg_nvert);
            }
            if (g_counts)
            {
                printf("counts %d %u %u ram_count %u %u ovf %d\n", frames, (unsigned)rtl.m->dbg_npoly, (unsigned)rtl.m->dbg_nvert,
                       (unsigned)rtl.m->dbg_ncp, (unsigned)rtl.m->dbg_ncv, (int)rtl.ovf);
                rtl.ovf = false;
            }
            gd.g->FlushRequest = 1;
            gd.g->FlushAttributes = fattr;
            rtl.m->fill = fill_next(); rtl.m->fill_s = fills_next();
            ds_vblank(gd.g);
            rtl.swapped = false;
            rtl.m->vblank = 1;
            rtl.cycle();
            rtl.m->vblank = 0;
            for (u64 w = 0; !rtl.swapped; w++)
            {
                rtl.cycle();
                if (w > 1000000) {
                    auto* r = rtl.m->rootp;
                    fprintf(stderr, "frame %d: no swap (sort st %d k %d swap_go %d upc %03x)\n", frames,
                            SORT_ST(r), SORT_K(r),
                            r->gpu3d_geom__DOT__swap_go, r->gpu3d_geom__DOT__u_eng__DOT__upc);
                    return 2;
                }
            }
            if (g_fillmid) { rtl.m->fill = !rtl.m->fill; rtl.m->fill_s = !rtl.m->fill_s; }
            if (!compare_frame(gd, rtl, frames, verbose)) bad++;
            if (!check_matrices(gd, rtl, frames)) bad++;
            {
                // from a frame's start to its last polygon's header (dsunits' `last`: without the swap's sort)
                static u64 fstart = 0;
                if (rtl.last_po > fstart) g_polycyc += rtl.last_po - fstart;
                fstart = rtl.cyc;
                // engine clocks for this flush's entries (the replay runs flat out)
                // against the time the game gave it: video frames since the last flush
                static u64 last = 0;
                static u32 lastf = 0;
                fcyc.push_back(rtl.cyc - last);
                if (frames > 0) futil.push_back((double)(rtl.cyc - last) / ((fframe - lastf) * 1120340.0));
                // the DS's time for the same entries: melonDS's command timing (exact against the DS within a
                // cycle: ds-rules, gxtime runs 3-8; build with GEOM_CHEAP=0), its CycleCount accumulated (trace
                // mode never runs GPU3D::Run), in system cycles; x2 for 67 MHz clocks
                static s64 ds_last = 0;
                s64 ds_now = gd.g->CycleCount;
                if (g_fstat && frames > 0)
                    printf("flush %d frame %u: %llu clocks, %u frames, util %.2f, polys %u verts %u | DS %lld system cycles = %lld clocks, ours %.2fx\n",
                           frames, fframe, (unsigned long long)(rtl.cyc - last), fframe - lastf,
                           (double)(rtl.cyc - last) / ((fframe - lastf) * 1120340.0), gd.g->RenderNumPolygons, 0u,
                           (long long)(ds_now - ds_last), 2 * (long long)(ds_now - ds_last),
                           (double)(rtl.cyc - last) / std::max<s64>(1, 2 * (ds_now - ds_last)));
                ds_last = ds_now;
                last = rtl.cyc;
                lastf = fframe;
            }
            rtl.recs.clear(); rtl.order.assign(2048, -1);   // (not before the VBlank: with PSW the order is out by then)
            frames++;
            g_cur_frame = frames;
            if (max_frames && frames >= max_frames) break;
        }
        else if (k == 'R')
        {
            // a directed trace's register read, issued at once (not after the engine is idle, as --mread does): it can be
            // served while entries the DS timing model has not released yet wait (engine31 step 2's MMIO test); the value
            // is not compared (melonDS has executed every entry by now)
            u32 a = t.get<u32>();
            u32 v = rtl.read(a);
            g_async_reads++;
            if (verbose) printf("R %08X = %08X at cycle %llu\n", a, v, (unsigned long long)rtl.cyc);
        }
        else if (k == 'W')
        {
            // a directed trace's register write (DISP_1DOT_DEPTH), once the engine is idle (melonDS has executed every entry)
            u32 a = t.get<u32>(), v = t.get<u32>();
            if (!rtl.wait_idle()) { fprintf(stderr, "entry %llu: RTL not idle\n", (unsigned long long)entries); return 2; }
            gd.g->Write32(a, v);
            rtl.write(a, v);
        }
        else if (k == 'V')
        {
            t.get<u32>();
            t.i += 9;
            static const u32 sz[9] = {128, 128, 128, 128, 64, 16, 16, 32, 16};
            for (int b = 0; b < 9; b++) t.i += sz[b] * 1024;
        }
        else { fprintf(stderr, "bad record\n"); return 1; }
    }
    if (rtl.eq_bad) { bad++; printf("EQ: %llu cycles where the reference front disagrees\n", (unsigned long long)rtl.eq_bad); }
    if (g_async_reads) printf("%llu directed reads served\n", (unsigned long long)g_async_reads);
    if (g_swords) printf("save state: the words of %llu VIEWPORTs read back\n", (unsigned long long)g_nvpw);
    if (g_sws_change) printf("swap bit 0: %llu lists after a swap with the other bit, %llu of them in another order for it\n",
                             (unsigned long long)g_sws_change, (unsigned long long)g_sws_order);
    printf("%s: %d frames, %llu entries, %llu test results, %d differ; RTL %llu cycles, model waited %llu, writes waited %llu, to the last polygon %llu\n",
           path, frames, (unsigned long long)entries, (unsigned long long)g_tests, bad, (unsigned long long)rtl.cyc,
           (unsigned long long)rtl.stall_cycles, (unsigned long long)rtl.wait_cycles, (unsigned long long)g_polycyc);
    if (!futil.empty())
    {
        std::vector<double> u = futil;
        std::sort(u.begin(), u.end());
        printf("engine time / time between flushes: p50 %.2f p90 %.2f max %.2f\n", u[u.size() / 2], u[u.size() * 9 / 10], u.back());
    }
    if (!fcyc.empty())
    {
        std::vector<u64> v(fcyc.begin() + 1, fcyc.end());
        if (!v.empty())
        {
            std::sort(v.begin(), v.end());
            printf("clocks per flush (after the first): p50 %llu p90 %llu max %llu (a video frame is 1,120,340 at 67 MHz)\n",
                   (unsigned long long)v[v.size() / 2], (unsigned long long)v[v.size() * 9 / 10], (unsigned long long)v.back());
        }
    }
    if (!rtl.sort_clk.empty())
    {
        std::vector<u64> v = rtl.sort_clk;
        std::sort(v.begin(), v.end());
        printf("sort clocks (swap to so_done): p50 %llu max %llu\n", (unsigned long long)v[v.size() / 2], (unsigned long long)v.back());
    }
    prof_report();
    return bad ? 2 : 0;
}


// ------------------------------------------------------------------ synthetic streams
static bool g_edge = false;
// Random frames through the register port (command ports, packed FIFO writes,
// GXSTAT and DISP_1DOT_DEPTH), on melonDS by GPU3D::Write32 and draining the
// PIPE after every write.
struct Gen
{
    std::mt19937 rng;
    std::vector<std::pair<u32, u32>> w;     // (address, value)
    explicit Gen(u32 seed) : rng(seed) {}
    u32 r(u32 n) { return rng() % n; }
    bool chance(u32 pct) { return r(100) < pct; }
    s32 rs(s32 lo, s32 hi) { return lo + (s32)(rng() % (u32)(hi - lo + 1)); }
    u32 fx(s32 range) { return (u32)rs(-range, range); }
    // full-range matrices wrap positions, and wrapped polygons can need more
    // than the 10 clip vertices melonDS has room for (a stack overrun there):
    // only with --wild
    bool wild = false;
    u32 big() { return (wild && chance(20)) ? rng() : fx(chance(50) ? 0x1800 : (chance(50) ? 0x10000 : 0xFFFFF)); }
    void port(u8 c, u32 v) { w.push_back({0x04000440 + (c - 0x10) * 4, v}); }
    void cmd(u8 c, std::initializer_list<u32> ps)
    {
        if (ps.size() == 0) port(c, rng());
        for (u32 v : ps) port(c, v);
    }
    // a packed word of up to four commands followed by their parameters
    void packed(const std::vector<std::pair<u8, std::vector<u32>>>& cs)
    {
        u32 word = 0;
        for (size_t i = 0; i < cs.size(); i++) word |= (u32)cs[i].first << (8 * i);
        w.push_back({0x04000400, word});
        for (auto& c : cs) for (u32 v : c.second) w.push_back({0x04000400, v});
    }
    u32 v16(s32 range) { return (u32)(u16)rs(-range, range); }
    u32 n10() { return (u32)r(1 << 30); }
    u32 col() { return (u32)r(1 << 15); }
    void matrix(u8 c, int n, bool sane)
    {
        std::vector<u32> ps;
        for (int i = 0; i < n; i++) ps.push_back(sane ? fx((i % 5 == 0) ? 0x1400 : 0x0C00) : big());
        for (u32 v : ps) port(c, v);
    }
    void projection()
    {
        cmd(0x10, {0});
        if (chance(20)) { matrix(0x16, 16, false); return; }
        double fov = 0.5 + r(100) / 60.0, nearz = 0.05 + r(100) / 100.0, farz = nearz + 1 + r(400) / 10.0;
        double f = 1 / tan(fov / 2), a = 256.0 / 192.0;
        s32 m[16] = {0};
        m[0] = (s32)(f / a * 4096); m[5] = (s32)(f * 4096);
        m[10] = (s32)((nearz + farz) / (nearz - farz) * 4096); m[11] = -4096;
        m[14] = (s32)(2 * nearz * farz / (nearz - farz) * 4096);
        for (int i = 0; i < 16; i++) port(0x16, (u32)m[i]);
    }
    void modelview()
    {
        cmd(0x10, {r(2) ? 2u : 1u});
        cmd(0x15, {});
        if (chance(70)) cmd(0x1C, {fx(0x4000), fx(0x4000), (u32)rs(-0x30000, -0x1000)});
        if (chance(40)) matrix(0x19, 12, true);
        if (chance(30)) matrix(0x1A, 9, true);
        if (chance(30)) cmd(0x1B, {fx(0x2000), fx(0x2000), fx(0x2000)});
        if (chance(20)) matrix(0x18, 16, !chance(30));
        if (chance(10)) matrix(0x17, 12, !chance(30));
    }
    void stack()
    {
        u32 m = r(4);
        cmd(0x10, {m});
        switch (r(5))
        {
        case 0: cmd(0x11, {}); break;
        case 1: cmd(0x12, {chance(80) ? 1u : r(64)}); break;
        case 2: cmd(0x13, {r(32)}); break;
        case 3: cmd(0x14, {r(32)}); break;
        default: if (chance(50)) cmd(0x1C, {fx(0x2000), fx(0x2000), fx(0x2000)}); else cmd(0x1B, {fx(0x1800), fx(0x1800), fx(0x1800)});
        }
    }
    void lights()
    {
        for (int l = 0; l < 4; l++)
        {
            if (chance(60)) cmd(0x32, {(u32)(l << 30) | n10()});
            if (chance(60)) cmd(0x33, {(u32)(l << 30) | col()});
        }
        if (chance(70)) cmd(0x30, {(u32)rng() & 0x7FFFFFFF});
        if (chance(70)) cmd(0x31, {(u32)rng() & 0x7FFFFFFF});
        if (chance(20)) for (int i = 0; i < 32; i++) port(0x34, rng());
    }
    void vertex(s32 range)
    {
        switch (r(8))
        {
        case 0: case 1: cmd(0x23, {v16(range) | (v16(range) << 16), v16(range)}); break;
        case 2: cmd(0x24, {(u32)r(1 << 30)}); break;
        case 3: cmd(0x25, {v16(range) | (v16(range) << 16)}); break;
        case 4: cmd(0x26, {v16(range) | (v16(range) << 16)}); break;
        case 5: cmd(0x27, {v16(range) | (v16(range) << 16)}); break;
        default: cmd(0x28, {(u32)r(1 << 30) & 0x3F8FE3F8u}); break;   // small deltas
        }
    }
    void batch()
    {
        u32 attr = (u32)rng() & 0x3F1FF8FF;
        if (chance(60)) attr |= 0xC0;                                   // show both faces
        if (chance(50)) attr = (attr & ~0x1F0000u) | (31u << 16);
        cmd(0x29, {attr});
        u32 tp = (u32)rng();
        if (chance(50)) tp &= 0x3FFFFFFF;
        cmd(0x2A, {tp});
        if (chance(50)) cmd(0x2B, {(u32)rng()});
        if ((tp >> 30) && chance(60))
        {
            cmd(0x10, {3});
            if (chance(50)) cmd(0x15, {}); else matrix(0x17, 12, true);
            if (chance(50)) matrix(0x19, 12, true);
            cmd(0x10, {2});
        }
        cmd(0x40, {r(4)});
        int n = 3 + r(14);
        s32 range = chance(70) ? 0x1800 : 0x7FFF;
        for (int i = 0; i < n; i++)
        {
            if (chance(40)) cmd(0x20, {col()});
            if (chance(30)) cmd(0x21, {n10()});
            if (chance(40)) cmd(0x22, {(u32)rng()});
            if (chance(5)) cmd(0x30, {(u32)rng()});
            vertex(range);
        }
        if (chance(80)) cmd(0x41, {});
        if (chance(15)) cmd(0x70, {v16(0x2000) | (v16(0x2000) << 16), v16(0x2000) | (v16(0x1000) << 16), v16(0x1000) | (v16(0x1000) << 16)});
        if (chance(10)) cmd(0x71, {v16(0x2000) | (v16(0x2000) << 16), v16(0x2000)});
        if (chance(10)) cmd(0x72, {n10()});
    }
    // Directed frames: every vertex of a polygon is just outside one x or y plane (comp - w, or -w - comp,
    // 1..21 units), w varies with z and the other axis crosses its planes, so the clipper interpolates
    // before it reaches that plane: the rounding of ClipSegment decides whether a vertex survives.
    void frame_edge()
    {
        cmd(0x60, {0xBFFF0000});
        for (int b = 0; b < 24; b++)
        {
            int a = r(2), o = 1 - a;
            s32 sg = r(2) ? 1 : -1, d0 = 1 + r(6);
            s32 m[16] = {0};
            m[4 * a + a] = sg * 0x100; m[8 + a] = sg * 0x1000; m[12 + a] = sg * d0;
            m[4 * o + o] = 0x1000; m[10] = 0x1000; m[11] = 0x1000;
            cmd(0x10, {0});
            for (int i = 0; i < 16; i++) port(0x16, (u32)m[i]);
            cmd(0x10, {2}); cmd(0x15, {});
            cmd(0x29, {0xC0u | (31u << 16) | ((u32)r(64) << 24)});
            cmd(0x40, {r(2)});
            int n = 3 + r(2);
            for (int i = 0; i < n; i++)
            {
                s32 va = chance(50) ? r(24) : r(0x3001), vo = rs(-0x7000, 0x7000), vz = chance(70) ? rs(-0x7000, 0x7000) : rs(0x400, 0x7000); if (vz == 0) vz = 1;
                s32 xy[2]; xy[a] = va; xy[o] = vo;
                cmd(0x23, {(u32)(u16)xy[0] | ((u32)(u16)xy[1] << 16), (u32)(u16)vz});
            }
            cmd(0x41, {});
        }
        cmd(0x50, {0});
    }
    void frame()
    {
        if (g_edge) { frame_edge(); return; }
        if (chance(30)) cmd(0x60, {(u32)rng()}); else cmd(0x60, {0xBFFF0000});
        if (chance(15)) w.push_back({0x04000610, (u32)r(0x8000)});
        if (chance(10)) w.push_back({0x04000600, 0x8000u | ((u32)r(3) << 30)});   // clear the stack error
        projection();
        modelview();
        lights();
        int nb = 1 + r(12);
        for (int b = 0; b < nb; b++)
        {
            if (chance(30)) stack();
            if (chance(20)) modelview();
            if (chance(10))
            {
                // an incomplete multi-parameter command, then another one (ExecParamCount carries over)
                u8 c = (u8)(0x16 + r(7));
                for (int i = 0, k = 1 + r(5); i < k; i++) port(c, big());
            }
            if (chance(10))
                packed({{0x15, {}}, {0x1C, {fx(0x1000), fx(0x1000), fx(0x1000)}}, {0x11, {}}, {0x12, {1}}});
            batch();
        }
        cmd(0x50, {r(4)});
    }
};

bool drain(Golden& gd)
{
    for (int i = 0; !gd.g->CmdPIPE.IsEmpty(); i++)
    {
        if (i > 100000) return false;
        gd.g->ExecuteCommand();
    }
    return true;
}

bool g_wild = false;

int run_synth(int nframes, u32 seed, bool verbose)
{
    Golden gd;
    Rtl rtl;
    Gen gen(seed);
    gen.wild = g_wild;
    int bad = 0;
    u64 writes = 0;
    for (int f = 0; f < nframes; f++)
    {
        gen.w.clear();
        gen.frame();
        size_t wi = 0;
        for (auto [a, v] : gen.w)
        {
            wi++;
            rtl.write(a, v);
            gd.g->Write32(a, v);
            writes++;
            if (!drain(gd)) { fprintf(stderr, "melonDS did not drain\n"); return 1; }
            u8 c = (a >= 0x04000440 && a < 0x040005CC) ? (u8)(((a & 0x1FC) >> 2)) : 0;
            if (c >= 0x70 && c <= 0x72 && gd.g->ExecParamCount == 0)
                if (!check_tests(gd, rtl, c, writes)) bad++;
            {
                auto* rr = rtl.m->rootp;
                // CurCommand: the packed word shifted to its current command's byte (gxfront a2's pointer form)
                const unsigned pk_p = rr->gpu3d_geom__DOT__u_front__DOT__pk_p;
                const u32 pk_cur = pk_p >= 4 ? 0u : (u32)rr->gpu3d_geom__DOT__u_front__DOT__pk_w >> (8 * pk_p);
                // the parameter words it already has: pk_pc, or with SRCH1 pk_c, the next one's number from 1 (the one not in use keeps its reset value)
                const unsigned pk_pc = rr->gpu3d_geom__DOT__u_front__DOT__pk_pc + rr->gpu3d_geom__DOT__u_front__DOT__pk_c - 1u;
                if (rr->gpu3d_geom__DOT__u_front__DOT__pk_nc != gd.g->NumCommands ||
                    (gd.g->NumCommands && (pk_cur != gd.g->CurCommand ||
                                           pk_pc != gd.g->ParamCount)))
                {
                    printf("write %llu (%08X = %08X): packer melonDS %u %08X %u RTL %u %08X %u\n", (unsigned long long)writes, a, v,
                           gd.g->NumCommands, gd.g->CurCommand, gd.g->ParamCount, rr->gpu3d_geom__DOT__u_front__DOT__pk_nc,
                           pk_cur, pk_pc);
                    return 2;
                }
            }
            if (g_lock && c != 0x50 && f >= g_lockframe)
            {
                if (!rtl.wait_idle(200000)) { printf("write %llu: not idle\n", (unsigned long long)writes); return 2; }
                auto* rr = rtl.m->rootp;
                bool identok = true;
#ifdef GEOM_RF_PUMP
                // (RF_PUMP: the pumped file's one copy; build with -CFLAGS -DGEOM_RF_PUMP beside -GRF_PUMP=1)
                auto RF = [&](u32 a) { return (u32)rr->gpu3d_geom__DOT__u_eng__DOT__g_rf_pump__DOT__u_rf__DOT__mem[a & 2047]; };
#else
                auto RF = [&](u32 a) { return (u32)rr->gpu3d_geom__DOT__u_eng__DOT__g_rf_copy__DOT__u_rfa__DOT__mem[a & 2047]; };
#endif
                for (int k = 0; k < 16; k++)
                    if (RF(RF_IDENT + k) != ((k % 5 == 0) ? 0x1000u : 0u)) identok = false;
                if (!identok) printf("write %llu (%08X = %08X): IDENT rows changed\n", (unsigned long long)writes, a, v);
#if GEOM_FF
                // FF: CurVertex lives in its latch (the dispatcher decodes vertices without the words)
                auto CV = [&](int k) { return (u32)rr->gpu3d_geom__DOT__u_eng__DOT__at_v[k]; };
#else
                auto CV = [&](int k) { return RF(RF_CURV + k); };
#endif
                if ((u16)CV(0) != (u16)gd.g->CurVertex[0] ||
                    (u16)CV(1) != (u16)gd.g->CurVertex[1] ||
                    (u16)CV(2) != (u16)gd.g->CurVertex[2])
                {
                    printf("write %llu (%08X = %08X): CurVertex melonDS %04X %04X %04X RTL %04X %04X %04X (ExecParamCount %u pi %u)\n",
                           (unsigned long long)writes, a, v, (u16)gd.g->CurVertex[0], (u16)gd.g->CurVertex[1], (u16)gd.g->CurVertex[2],
                           (u16)CV(0), (u16)CV(1), (u16)CV(2),
                           gd.g->ExecParamCount, rr->gpu3d_geom__DOT__u_eng__DOT__pi);
                    return 2;
                }
                if (!identok || !check_matrices(gd, rtl, f) || rtl.m->dbg_npoly != gd.g->NumPolygons)
                {
                    printf("write %llu (%08X = %08X) cmd %02X: diverged (polys melonDS %u RTL %u) at cycle %llu\n", (unsigned long long)writes,
                           a, v, c, gd.g->NumPolygons, rtl.m->dbg_npoly, (unsigned long long)rtl.cyc);
                    printf("  last writes:");             // (command port writes as CC:value)
                    for (size_t n = 0, at = wi - 1; n < 48; n++)
                        if (at + n >= 47 && at + n - 47 < gen.w.size())
                        {
                            auto [wa, wv] = gen.w[at + n - 47];
                            if (wa == 0x04000400) printf(" FIFO:%08X", wv); else printf(" %02X:%08X", (wa & 0x1FC) >> 2, wv);
                        }
                    printf("\n  RTL PARAM:");
                    for (int k = 0; k < 16; k++) printf(" %08X", RF(0x80 + k));
                    printf("\n  melonDS params:");
                    for (int k = 0; k < 16; k++) printf(" %08X", gd.g->ExecParams[k]);
                    printf("\n  RTL POS:");
                    for (int k = 0; k < 16; k++) printf(" %08X", RF(0x10 + k));
                    printf("\n  melonDS PosMatrix:");
                    for (int k = 0; k < 16; k++) printf(" %08X", gd.g->PosMatrix[k]);
                    printf("\n");
                    u32 wrp = rr->gpu3d_geom__DOT__u_front__DOT__wr;
                    for (int k = 6; k >= 1; k--) {
                        u64 e = rr->UENT(mem)[(wrp - k) & 511];
                        printf("  RAM[%u] = %02X %08X\n", (wrp - k) & 511, (u32)(e >> 32), (u32)e);
                    }
                    printf("  mmode RTL %u melonDS %u; PolygonMode %u CurPolygonAttr %08X ZeroDotWLimit %06X DispCnt %08X\n",
                           RF(RF_MMODE), gd.g->MatrixMode, gd.g->PolygonMode, gd.g->CurPolygonAttr,
                           gd.g->ZeroDotWLimit, gd.g->DispCnt);
                    for (int k = 0; k < 4; k++)
                        printf("  TVB[%d] %08X %08X %08X %08X\n", k, gd.g->TempVertexBuffer[k].Position[0], gd.g->TempVertexBuffer[k].Position[1],
                               gd.g->TempVertexBuffer[k].Position[2], gd.g->TempVertexBuffer[k].Position[3]);
                    for (int sl = 0; sl < 6; sl++)
                    {
                        u32 g = RF(RF_SLOT + sl);
                        printf("  RTL slot %d (group %u) P %08X %08X %08X %08X\n", sl, (g - RF_GRP) / 16,
                               RF(g), RF(g + 1), RF(g + 2), RF(g + 3));
                    }
                    for (auto& [idx, rec] : rtl.recs)
                    {
                        printf("  RTL poly %d: n %u attr %08X\n", idx, bits(rec.h, 77, 4), rec.h[0]);
                        for (auto& b : rec.v) printf("    x %u y %u z %06X w %04X\n", bits(b.data(), 0, 9), bits(b.data(), 9, 8), bits(b.data(), 17, 24), bits(b.data(), 41, 16));
                    }
                    return 2;
                }
            }
        }
        for (u64 wt = 0; !rtl.m->dbg_flush; wt++)
        {
            rtl.cycle();
            if (wt > 50000000) { fprintf(stderr, "synth frame %d: RTL never reached the flush\n", f); dbg(rtl, "stuck"); return 2; }
        }
        if (!rtl.wait_idle()) { fprintf(stderr, "synth frame %d: not idle\n", f); dbg(rtl, "stuck"); return 2; }
        if (getenv("GEOM_PKREAD") && f == nframes - 1)         // (last: a read behind the SWAP_BUFFERS, and its VBlank 20,000 clocks later)
        {
            rtl.pk_vb = rtl.cyc + 20000; u64 c0 = rtl.cyc; rtl.read(seed & 1 ? 0x04000680 : 0x04000640);
            printf("PKREAD behind a SWAP_BUFFERS: %llu clocks, the VBlank came at 20000\n", (unsigned long long)(rtl.cyc - c0));
            printf("%d differ\n", bad); return bad ? 2 : 0;
        }
        u32 st = rtl.read(0x04000600);
        u32 gst = gd.g->Read32(0x04000600);
        if ((st & 0xBF02) != (gst & 0xBF02))
        { bad++; fprintf(stderr, "synth frame %d: GXSTAT melonDS %08X RTL %08X\n", f, gst, st); }
        if (rtl.m->dbg_npoly != gd.g->NumPolygons || rtl.m->dbg_nvert != gd.g->NumVertices)
        {
            bad++;
            fprintf(stderr, "synth frame %d: counts melonDS %u/%u RTL %u/%u\n", f, gd.g->NumPolygons, gd.g->NumVertices,
                    rtl.m->dbg_npoly, rtl.m->dbg_nvert);
        }
        bool govf = gd.g->DispCnt & (1 << 13);
        if (govf != rtl.ovf) { bad++; fprintf(stderr, "synth frame %d: overflow melonDS %d RTL %d\n", f, govf, rtl.ovf); }
        gd.g->DispCnt &= ~(1u << 13);
        rtl.ovf = false;
        rtl.m->fill = fill_next(); rtl.m->fill_s = fills_next();
        ds_vblank(gd.g);
        rtl.swapped = false;
        rtl.pk_swap = false; rtl.m->vblank = 1;
        rtl.cycle();
        rtl.m->vblank = 0;
        for (u64 wt = 0; !rtl.swapped; wt++)
        {
            rtl.cycle();
            if (wt > 1000000) { fprintf(stderr, "synth frame %d: no swap\n", f); return 2; }
        }
        if (g_fillmid) { rtl.m->fill = !rtl.m->fill; rtl.m->fill_s = !rtl.m->fill_s; }
        if (!compare_frame(gd, rtl, f, verbose)) bad++;
        if (!check_matrices(gd, rtl, f)) bad++;
        rtl.recs.clear(); rtl.order.assign(2048, -1);   // (not before the VBlank: with PSW the order is out by then)
    }
    if (rtl.eq_bad) { bad++; printf("EQ: %llu cycles where the reference front disagrees\n", (unsigned long long)rtl.eq_bad); }
    if (g_sws_change) printf("swap bit 0: %llu lists after a swap with the other bit, %llu of them in another order for it\n",
                             (unsigned long long)g_sws_change, (unsigned long long)g_sws_order);
    if (g_fillss) printf("fill: %llu swaps with it off, %llu on\n", (unsigned long long)g_fill_n[0], (unsigned long long)g_fill_n[1]);
    printf("synth seed %u: %d frames, %llu writes, %llu test results, %d differ (%llu vertex colours beyond 9 bits)\n", seed, nframes,
           (unsigned long long)writes, (unsigned long long)g_tests, bad, (unsigned long long)g_wide_colors);
    return bad ? 2 : 0;
}

// ------------------------------------------------------------------ timing
// The front's timing against melonDS's GPU3D::Run, system cycle by system
// cycle: melonDS's timestamp advances one cycle per tick and Run() is called;
// the synthetic writes go to the RTL's port, and to melonDS (Write32, after
// that cycle's Run) in the system cycle where the RTL counts the write's
// entries into the FIFO (phase B, after the cycle's step), or where the write
// completes if it stages none. The front's GXSTAT bits (FIFO level, empty,
// half, busy, push/pop and test bits, stack pointers, IRQ mode) are compared
// after every system cycle. Writes wait while the FIFO holds 240 entries or
// more, so the FIFO-full stall is not exercised here.
int g_timing = 0;
// GXSTAT bits gpu3d_gxfront reads as 0 since the playability-first relax (docs/plan-next.md section 18): bit 14, the
// matrix stack push/pop busy
static const u32 GXSTAT_RELAX = 1u << 14;
// --dstime TRACE [--frames N]: the DS's time for a census trace's frames, by melonDS's command timing (exact
// against the DS within a cycle: ds-rules, gxtime runs 3-8; build with GEOM_CHEAP=0). Each entry is written to its
// command port as soon as the 256-entry FIFO has room (a DMA feed: one write a system cycle at most), GPU3D::Run
// stepped one system cycle at a time; at each flush record the time until the engine is idle (GXSTAT bit 27 clear,
// FIFO and pipe empty), then a VBlank. Prints system cycles a flush and x2 (67 MHz clocks).
int run_dstime(const char* path, int max_frames)
{
    Golden gd;
    Trace tr;
    if (!tr.load(path)) { fprintf(stderr, "dstime: cannot load %s\n", path); return 2; }
    tr.i = 8;
    u64 t = 0, t0 = 0;
    int frames = 0;
    auto step = [&]() { t++; gd.nds->ARM9Timestamp = t << gd.nds->ARM9ClockShift; gd.g->Run(); };
    auto idle = [&]() { return !(gd.g->GXStat & (1u << 27)) && gd.g->CmdFIFO.IsEmpty() && gd.g->CmdPIPE.IsEmpty(); };
    while (tr.i < tr.d.size())
    {
        char k = (char)tr.get<u8>();
        if (k == 'C')
        {
            u8 c = tr.get<u8>(); u32 v = tr.get<u32>();
            for (u64 g = 0; gd.g->CmdFIFO.Level() >= 256; g++) { step(); if (g > 100000000) { printf("dstime: FIFO stuck\n"); return 2; } }
            if (c >= 0x10 && c <= 0x72) gd.g->Write32(0x04000400 + 0x40 + (u32)(c - 0x10) * 4, v);
            step();
        }
        else if (k == 'F')
        {
            u32 fframe = tr.get<u32>(); tr.get<u32>(); tr.get<u32>(); tr.get<u32>(); tr.get<u32>();
            tr.i += 1 + 64 + 16 + 4 + 4 + 32 + 4 + 4;
            for (u64 g = 0; !idle() && !gd.g->FlushRequest; g++) { step(); if (g > 100000000) { printf("dstime: never idle\n"); return 2; } }
            for (u64 g = 0; !gd.g->CmdPIPE.IsEmpty() || !gd.g->CmdFIFO.IsEmpty(); g++) { step(); if (g > 100000000) break; }
            if (frames > 0)
                printf("dstime flush %d frame %u: DS %llu system cycles = %llu clocks\n", frames, fframe,
                       (unsigned long long)(t - t0), 2 * (unsigned long long)(t - t0));
            ds_vblank(gd.g);
            step();
            t0 = t;
            frames++;
            if (max_frames && frames >= max_frames) break;
        }
        else if (k == 'R') tr.get<u32>();     // (a directed trace's read: no effect on the DS's time here)
        else if (k == 'W') { tr.get<u32>(); tr.get<u32>(); }
        else if (k == 'V')
        {
            tr.get<u32>(); tr.i += 9;
            static const u32 size[9] = { 0x20000, 0x20000, 0x20000, 0x20000, 0x10000, 0x4000, 0x4000, 0x8000, 0x4000 };
            for (int b = 0; b < 9; b++) tr.i += size[b];
        }
        else { printf("dstime: unknown record %c at %zu\n", k, tr.i - 1); return 2; }
    }
    return 0;
}

int run_timing(int nframes, u32 seed)
{
    Golden gd;
    Rtl rtl;
    Gen gen(seed);
    auto* r = rtl.m->rootp;
    if (!(rtl.cyc & 1)) rtl.cycle();            // the next clock is a tick
    u64 t = 0, writes = 0, bad = 0;
    // the new spec: melonDS's GXSTAT with the bits the relax reads as 0 (docs/plan-next.md section 18) cleared
    auto mel_stat = [&]() {
        u32 lv = gd.g->CmdFIFO.Level();
        return (gd.g->GXStat | ((gd.g->PosMatrixStackPointer & 0x1F) << 8) | ((gd.g->ProjMatrixStackPointer & 1) << 13) |
                (lv << 16) | (lv < 128 ? (1u << 25) : 0) | (lv == 0 ? (1u << 26) : 0)) & ~GXSTAT_RELAX;
    };
    auto syscycle = [&](bool req, u32 a, u32 v, bool& counted, bool& done, bool vb = false) {
        // RTL: the tick clock, then phase B
        counted = false; done = false;
        for (int k = 0; k < 2; k++)
        {
            rtl.m->vblank = vb && k == 0;
            rtl.m->io_req = req && !done; rtl.m->io_we = 1; rtl.m->io_be = 0xF;
            rtl.m->io_addr = (a >> 2) & 0xFF; rtl.m->io_wdata = v;
            rtl.m->clk = 0; rtl.m->tick = rtl.cyc & 1; rtl.m->eval();
            if (req && !done && !rtl.m->io_wait) done = true;
            if (r->gpu3d_geom__DOT__u_front__DOT__count_now) counted = true;
            rtl.cycle();
        }
        rtl.m->io_req = 0; rtl.m->io_we = 0; rtl.m->vblank = 0;
        // melonDS: this cycle's Run; the VBlank after it (the RTL's flush clears at the tick's edge, after
        // that tick's step)
        t++;
        gd.nds->ARM9Timestamp = t << gd.nds->ARM9ClockShift;
        gd.g->Run();
        if (vb) ds_vblank(gd.g);
    };
    for (int f = 0; f < nframes; f++)
    {
        gen.w.clear();
        gen.frame();
        size_t wi = 0;
        u32 gap = 0;
        bool pend = false, applied = false;
        u32 a = 0, v = 0;
        for (u64 guard = 0; wi < gen.w.size() || pend; guard++)
        {
            if (guard > 50000000)
            {
                printf("timing frame %d: stuck (write %zu/%zu pend %d %08X=%08X, RTL f %u p %u flush %d wait %d act %d; melonDS fifo %u pipe %u flush %d stall %d)\n",
                       f, wi, gen.w.size(), pend, a, v, r->gpu3d_geom__DOT__u_front__DOT__f, r->gpu3d_geom__DOT__u_front__DOT__p,
                       rtl.m->dbg_flush, rtl.m->io_wait, r->gpu3d_geom__DOT__u_front__DOT__act, gd.g->CmdFIFO.Level(), gd.g->CmdPIPE.Level(),
                       gd.g->FlushRequest, (gd.nds->CPUStop & CPUStop_GXStall) != 0);
                printf("  RTL wr %u dp %u mx %u upc %03x\n", r->gpu3d_geom__DOT__u_front__DOT__wr, r->gpu3d_geom__DOT__u_eng__DOT__dp_r,
                       r->gpu3d_geom__DOT__u_front__DOT__mx, r->gpu3d_geom__DOT__u_eng__DOT__upc);
                return 2;
            }
            if (!pend && gap == 0 && r->gpu3d_geom__DOT__u_front__DOT__f < 240)
            {
                a = gen.w[wi].first; v = gen.w[wi].second; wi++;
                pend = true; applied = false; writes++;
                gap = gen.r(8) == 0 ? gen.r(40) : gen.r(3);
            }
            else if (!pend && gap) gap--;
            bool counted, done;
            // a SWAP inside the frame (random packed bytes can hold 0x50) stops the geometry until VBlank,
            // and the cheap model can run up to 511 entries ahead of the engine: a VBlank every DS frame
            // (560,190 system cycles), as on the DS
            bool vb = t % 560190 == 560189;
            syscycle(pend, a, v, counted, done, vb);
            if (pend && !applied && (counted || done)) { gd.g->Write32(a, v); applied = true; }
            if (pend && done) pend = false;
            // melonDS takes a packed word's entries at once, the RTL as they are unpacked: no comparison
            // while the write's entries are partly counted
            bool partial = pend && applied && r->gpu3d_geom__DOT__u_front__DOT__st_a != r->gpu3d_geom__DOT__u_front__DOT__st_n;
            u32 ms = mel_stat() & 0xCFFFFF01u, rs = r->gpu3d_geom__DOT__gxstat & 0xCFFFFF01u;
            if (partial) ms = rs;
            static int cyc_bad = 0;
            if (getenv("TIMING_CYC") && cyc_bad < 3 && gd.g->CycleCount != (int)(short)(r->gpu3d_geom__DOT__u_front__DOT__tm >> 28) &&
                !(gd.g->CycleCount <= 0 && (short)(r->gpu3d_geom__DOT__u_front__DOT__tm >> 28) <= 0))
            {
                cyc_bad++;
                printf("  CYC t %llu w%llu %08X=%08X | mel cyc %d pipe %u fifo %u | rtl cyc %d p %u f %u | mel head %02X\n", (unsigned long long)t,
                       (unsigned long long)writes, a, v, gd.g->CycleCount, gd.g->CmdPIPE.Level(), gd.g->CmdFIFO.Level(),
                       (int)(short)(r->gpu3d_geom__DOT__u_front__DOT__tm >> 28), r->gpu3d_geom__DOT__u_front__DOT__p,
                       r->gpu3d_geom__DOT__u_front__DOT__f, gd.g->CmdPIPE.IsEmpty() ? 0xFFu : (u32)gd.g->CmdPIPE.Peek().Command);
            }
            if (getenv("TIMING_DBG") && t + 80 >= (u64)atoll(getenv("TIMING_DBG")) && t <= (u64)atoll(getenv("TIMING_DBG")))
                printf("  t %llu w%llu %08X=%08X cnt %d done %d | mel fifo %u pipe %u cyc %d | rtl f %u p %u cyc %d\n", (unsigned long long)t,
                       (unsigned long long)writes, a, v, counted, done, gd.g->CmdFIFO.Level(), gd.g->CmdPIPE.Level(), gd.g->CycleCount,
                       r->gpu3d_geom__DOT__u_front__DOT__f, r->gpu3d_geom__DOT__u_front__DOT__p,
                       (int)(short)(r->gpu3d_geom__DOT__u_front__DOT__tm >> 28));
            if (ms != rs)
            {
                if (bad < 10)
                    printf("timing: system cycle %llu (frame %d, write %llu %08X = %08X): GXSTAT melonDS %08X RTL %08X (CycleCount %d)\n",
                           (unsigned long long)t, f, (unsigned long long)writes, a, v, ms, rs, gd.g->CycleCount);
                bad++;
            }
        }
        // run until both are idle, then swap
        for (int k = 0; k < 200000 && (gd.g->GXStat & (1 << 27) || !gd.g->CmdPIPE.IsEmpty()); k++)
        {
            bool c_, d_;
            syscycle(false, 0, 0, c_, d_);
            u32 ms = mel_stat() & 0xCFFFFF01u, rs = r->gpu3d_geom__DOT__gxstat & 0xCFFFFF01u;
            if (ms != rs) { if (bad < 10) printf("timing: system cycle %llu (frame %d, drain): GXSTAT melonDS %08X RTL %08X\n",
                                                 (unsigned long long)t, f, ms, rs); bad++; }
        }
        // the swap at VBlank, in step on both
        {
            bool c_, d_;
            syscycle(false, 0, 0, c_, d_, true);
        }
    }
    printf("timing seed %u: %d frames, %llu writes, %llu system cycles, %llu differ\n", seed, nframes,
           (unsigned long long)writes, (unsigned long long)t, (unsigned long long)bad);
    return bad ? 2 : 0;
}

// --gxcost: the CPU-visible cost of single commands against the DS (hwref gxtime run 3 / run 8, system cycles per
// body), measured as the DS measured them: SWAP_BUFFERS, then setup-free prefix + n bodies queued behind it, a
// VBlank, and D(n) = system cycles until GXSTAT busy clears; cycles per body = (D(n2) - D(n1)) / (n2 - n1), n2 as
// many bodies as fit in 240 entries (at most 64), n1 = n2 / 4 (gxtime's n1/n2). The gated rows are the costs the
// cheap model charges (ds-rules "GX command costs"): |RTL - spec| <= 1.5, spec the DS's cost except where a rule was
// relaxed (R206, docs/plan-next.md section 18: MTX_MULT_4x4, POS_TEST and VEC_TEST cost 1 an entry, 16 / 2 / 1). The
// other rows are printed: the in-context controls and BOX_TEST's outcome-dependent costs (parked). Exit 1 when a
// gated row misses.
int run_gxcost()
{
    u8 np[256] = {};
    for (int c : {0x10, 0x12, 0x13, 0x14, 0x20, 0x21, 0x22, 0x24, 0x25, 0x26, 0x27, 0x28, 0x29, 0x2A, 0x2B, 0x30, 0x31, 0x32, 0x33,
                  0x40, 0x50, 0x60, 0x72}) np[c] = 1;
    np[0x16] = np[0x18] = 16; np[0x17] = np[0x19] = 12; np[0x1A] = 9; np[0x1B] = np[0x1C] = np[0x70] = 3;
    np[0x23] = np[0x71] = 2; np[0x34] = 32;
    using L = std::vector<u32>;
    auto XY = [](int x, int y) { return ((u32)x & 0xFFFF) | ((u32)y << 16); };
    const u32 NRMP = (0u & 0x3FF) | ((0u & 0x3FF) << 10) | (((u32)-511 & 0x3FF) << 20);
    const int Q = 0x400;
    const L ID44 = {0x18, 0x1000, 0, 0, 0, 0, 0x1000, 0, 0, 0, 0, 0x1000, 0, 0, 0, 0, 0x1000};
    const L TRI = {0x23, XY(0, 0), 0, 0x23, XY(Q, 0), 0, 0x23, XY(0, Q), 0};
    const L NTRI = {0x21, NRMP, 0x23, XY(0, 0), 0, 0x21, NRMP, 0x23, XY(Q, 0), 0, 0x21, NRMP, 0x23, XY(0, Q), 0};
    // gxtime's S0: END, identity matrices (mode 2 last), viewport, attributes, material, lights
    const L S0 = {0x41, 0x10, 0, 0x15, 0x10, 3, 0x15, 0x10, 2, 0x15, 0x60, (255u << 16) | (191u << 24),
                  0x29, 0x001F00C0, 0x2A, 0, 0x2B, 0, 0x20, 0x7FFF, 0x30, 0x7FFF | (0x2108u << 16), 0x31, 0};
    auto cat = [](L a, const L& b) { a.insert(a.end(), b.begin(), b.end()); return a; };
    struct T { const char* name; L setup, prefix, body; double ds; bool gate; double spec = 0; };   // spec 0: the DS's
    const std::vector<T> tests = {
        {"mult44_m0", {0x10, 0}, {}, ID44, 34.50, true, 16},
        {"mult44_m1", {0x10, 1}, {}, ID44, 35.00, true, 16},
        {"mult44_m2", {}, {}, ID44, 65.41, true, 16},
        {"mult44_m3", {0x10, 3}, {}, ID44, 33.00, true, 16},
        {"normal_l0", {}, {0x40, 0}, {0x21, NRMP}, 9.00, true},
        {"normal_l1", {0x29, 0x001F00C1}, {0x40, 0}, {0x21, NRMP}, 9.00, true},
        {"normal_l2", {0x29, 0x001F00C3}, {0x40, 0}, {0x21, NRMP}, 10.06, true},
        {"normal_l3", {0x29, 0x001F00C7}, {0x40, 0}, {0x21, NRMP}, 11.06, true},
        {"normal_l4", {0x29, 0x001F00CF}, {0x40, 0}, {0x21, NRMP}, 12.12, true},
        {"pos_test", {}, {}, {0x71, XY(0, 0), 0}, 7.12, true, 2},
        {"vec_test", {}, {}, {0x72, NRMP}, 5.25, true, 1},
        {"box_test", {}, {}, {0x70, XY(0, 0), XY(0, Q), XY(Q, Q)}, 257.10, true},
        {"box_test_out", {}, {}, {0x70, XY(0x3000, 0), XY(0, Q), XY(Q, Q)}, 102.93, false},
        {"box_test_partial", {}, {}, {0x70, XY(0xE00, 0), XY(0, 0x400), XY(Q, Q)}, 518.97, false},
        {"viewport", {}, {}, {0x60, (255u << 16) | (191u << 24)}, 0.75, false},
        {"shininess", {}, {}, cat({0x34}, L(32, 0x40302010)), 30.00, false},
        {"mtx_mode", {}, {}, {0x10, 2}, 0.75, false},
        {"tri_v16", {}, {0x40, 0}, TRI, 27.70, false},
        {"tri_nrm_v16_l1", {0x29, 0x001F00C1}, {0x40, 0}, NTRI, 28.65, false},
        {"tri_nrm_v16_l4", {0x29, 0x001F00CF}, {0x40, 0}, NTRI, 30.45, false},
        {"mult44_tri", {}, {0x40, 0}, cat(ID44, TRI), 80.25, false},
        {"identity_m2", {}, {}, {0x15}, 19.00, false},
    };
    Rtl rtl;
    auto* r = rtl.m->rootp;
    if (!(rtl.cyc & 1)) rtl.cycle();
    auto sys = [&](bool req, u32 a, u32 v, bool vb) {
        bool done = false;
        for (int k = 0; k < 2; k++)
        {
            rtl.m->vblank = vb && k == 0;
            rtl.m->io_req = req && !done; rtl.m->io_we = 1; rtl.m->io_be = 0xF;
            rtl.m->io_addr = (a >> 2) & 0xFF; rtl.m->io_wdata = v;
            rtl.m->clk = 0; rtl.m->tick = rtl.cyc & 1; rtl.m->eval();
            if (req && !done && !rtl.m->io_wait) done = true;
            rtl.cycle();
        }
        rtl.m->io_req = 0; rtl.m->io_we = 0; rtl.m->vblank = 0;
        return done;
    };
    bool stuck = false;
    auto wr = [&](u32 cmd, u32 v) {
        for (int g = 0; !sys(true, 0x04000400 + cmd * 4, v, false); g++)
            if (g > 2000000) { stuck = true; return; }
    };
    auto emit = [&](const L& l) {
        for (size_t i = 0; i < l.size();)
        {
            u32 c = l[i++];
            if (!np[c]) wr(c, 0);
            else for (int k = 0; k < np[c]; k++) wr(c, l[i++]);
        }
    };
    auto writes = [&](const L& l) { int n = 0; for (size_t i = 0; i < l.size(); i++) { int k = np[l[i]]; n += k ? k : 1; i += k; } return n; };
    auto busy = [&]() { return (rtl.m->dbg_gxstat >> 27) & 1; };       // (as a program reads it: with BSYE the engine's too)
    auto idle = [&]() { for (int g = 0; g < 4000000 && busy(); g++) sys(false, 0, 0, false); };
    auto drain = [&](const T& t, int n) -> u64 {
        emit(S0); emit(t.setup); idle();
        // the previous run's SWAP: one VBlank so no flush is pending, then the timed one
        sys(false, 0, 0, true); idle();
        wr(0x50, 0); emit(t.prefix);
        for (int k = 0; k < n; k++) emit(t.body);
        sys(false, 0, 0, true);
        u64 d = 1;
        for (; busy() && d < 4000000; d++) sys(false, 0, 0, false);
        return d;
    };
    int bad = 0;
    printf("%-18s %4s %4s %8s %8s %8s %8s %s\n", "gxcost", "n1", "n2", "RTL", "DS", "spec", "RTL-spec", "");
    for (const T& t : tests)
    {
        int wb = writes(t.body), wp = writes(t.prefix);
        int n2 = std::min(64, (240 - wp) / wb), n1 = std::max(1, n2 / 4);
        u64 d1 = drain(t, n1), d2 = drain(t, n2);
        double per = (double)((s64)d2 - (s64)d1) / (n2 - n1);
        double spec = t.spec ? t.spec : t.ds;
        bool miss = t.gate && std::fabs(per - spec) > 1.5;
        bad += miss || stuck;
        printf("%-18s %4d %4d %8.2f %8.2f %8.2f %+8.2f %s (%llu, %llu)\n", t.name, n1, n2, per, t.ds, spec, per - spec,
               stuck ? "STUCK" : miss ? "MISS" : t.gate ? "ok" : "(not gated)", (unsigned long long)d1, (unsigned long long)d2);
    }
    printf("gxcost: %d gated rows miss\n", bad);
    return bad ? 1 : 0;
}


// --gxtime FILE [FILTER]: hwref gxtime's rows (sim/gpu3d/gxtime_rows.txt) by its own measure: setup, SWAP_BUFFERS, prefix + n bodies queued
// behind it, a VBlank, D(n) = GXSTAT idle - the first drop of the FIFO's level, cycles a body = (D(n2) - D(n1)) / (n2 - n1), against the DS's.
// Without the CPU's polling loop, whose steps the DS's values carry (up to 9 cycles in D, so 0.19 a body with n2 - n1 = 48): a row is
// within when it is at most 5 % or those 9 cycles away. lat: from the model's last entry of a polygon to the engine's outcome, clocks
int run_gxtime(const char* path, const char* filt)
{
    struct T { std::string name; double ds; int n1, n2; u32 swap; std::vector<std::pair<u32, u32>> l[3]; };
    std::vector<T> tests;
    std::vector<std::pair<u32, u32>> S0;
    FILE* fp = fopen(path, "r");
    if (!fp) { perror(path); return 2; }
    static char ln[65536];
    while (fgets(ln, sizeof ln, fp))
    {
        if (ln[0] == '#') continue;
        std::vector<std::string> f(1);
        for (char* p = ln; *p && *p != '\n'; p++) if (*p == '|') f.emplace_back(); else f.back() += *p;
        if (f.size() < 8) continue;
        T t; t.name = f[0]; t.ds = atof(f[1].c_str()) / 100; t.n1 = atoi(f[2].c_str()); t.n2 = atoi(f[3].c_str());
        t.swap = strtoul(f[4].c_str(), nullptr, 16);
        for (int k = 0; k < 3; k++)
            for (const char* p = f[5 + k].c_str(); *p;)
            {
                char* q; u32 c = strtoul(p, &q, 16);
                while (*q == ':' || *q == ',') { u32 v = strtoul(q + 1, &q, 16); t.l[k].push_back({c, v}); }
                while (*q == ' ') q++;
                p = q;
            }
        if (t.name == "S0") S0 = t.l[0]; else if (!filt || strstr(t.name.c_str(), filt)) tests.push_back(t);
    }
    fclose(fp);
    Rtl rtl;
    if (!(rtl.cyc & 1)) rtl.cycle();
    auto sys = [&](bool req, u32 a, u32 v, bool vb) {
        bool done = false;
        for (int k = 0; k < 2; k++)
        {
            rtl.m->vblank = vb && k == 0;
            rtl.m->io_req = req && !done; rtl.m->io_we = 1; rtl.m->io_be = 0xF;
            rtl.m->io_addr = (a >> 2) & 0xFF; rtl.m->io_wdata = v;
            rtl.m->clk = 0; rtl.m->tick = rtl.cyc & 1; rtl.m->eval();
            if (req && !done && !rtl.m->io_wait) done = true;
            rtl.cycle();
        }
        rtl.m->io_req = 0; rtl.m->io_we = 0; rtl.m->vblank = 0;
        return done;
    };
    bool stuck = false;
    auto emit = [&](const std::vector<std::pair<u32, u32>>& l) {
        for (auto [c, v] : l)
            for (int g = 0; !sys(true, 0x04000400 + c * 4, v, false); g++) if (g > 2000000) { stuck = true; return; }
    };
    auto busy = [&]() { return (rtl.m->dbg_gxstat >> 27) & 1; };
    auto idle = [&]() { int g = 0; for (; g < 4000000 && busy(); g++) sys(false, 0, 0, false); if (g == 4000000) stuck = true; };
    u64 off = 0;
    auto drain = [&](const T& t, int n) -> u64 {
        emit(S0); emit(t.l[0]); idle();
        emit({{0x50, t.swap}}); emit(t.l[1]);
        for (int k = 0; k < n; k++) emit(t.l[2]);
        for (int k = 0; k < 20000; k++) sys(false, 0, 0, false);       // (from line 16 to the VBlank, shorter)
        u32 l0 = (rtl.m->dbg_gxstat >> 16) & 0x1FF;
        sys(false, 0, 0, true);
        u64 d = 1, first = 0;
        for (; busy() && d < 4000000; d++)
        {
            if (!first && ((rtl.m->dbg_gxstat >> 16) & 0x1FF) < l0) first = d;
            sys(false, 0, 0, false);
        }
        if (d >= 4000000) stuck = true;
        off = first;
        return d - first;
    };
    // the clocks from the last word of a body alone (an idle engine) to its first polygon's outcome
    auto lat = [&](const T& t) -> int {
        emit(S0); emit(t.l[0]); emit(t.l[1]); idle();
        auto b = t.l[2]; bool vtx = false;
        for (auto [c, v] : b) vtx |= c >= 0x23 && c <= 0x28;
        if (!vtx) return 0;
        while (b.size() && !(b.back().first >= 0x23 && b.back().first <= 0x28)) b.pop_back();
        for (size_t i = 0; i + 1 < b.size(); i++) emit({b[i]});
        for (int k = 0; k < 400; k++) sys(false, 0, 0, false);
        emit({b.back()});
        u64 c0 = rtl.cyc;
        for (int k = 0; k < 600; k++)
        {
            rtl.m->clk = 0; rtl.m->tick = rtl.cyc & 1; rtl.m->eval(); rtl.cycle();
            if (rtl.m->rootp->gpu3d_geom__DOT__oc_valid) { int r = (int)(rtl.cyc - c0); if (rtl.cyc & 1) ; else rtl.cycle(); return r; }
        }
        return -1;
    };
    int ok = 0, n = 0;
    printf("%-22s %8s %8s %6s   %6s %6s %6s  lat\n", "gxtime", "DS", "RTL", "ratio", "d1", "d2", "first");
    for (const T& t : tests)
    {
        int la = lat(t);
        u64 d1 = drain(t, t.n1), d2 = drain(t, t.n2);
        double per = (double)((s64)d2 - (s64)d1) / (t.n2 - t.n1);
        bool in = !stuck && (std::fabs(per - t.ds) <= .05 * t.ds || std::fabs(per - t.ds) * (t.n2 - t.n1) < 18.0);
        ok += in; n++;
        printf("%-22s %8.2f %8.2f %6.2f %c %6llu %6llu %6llu %4d%s\n", t.name.c_str(), t.ds, per, per / t.ds, in ? ' ' : per > t.ds ? '+' : '-',
               (unsigned long long)d1, (unsigned long long)d2, (unsigned long long)off, la, stuck ? " STUCK" : "");
        fflush(stdout);
        if (stuck) break;
    }
    printf("gxtime: %d of %d rows within\n", ok, n);
    return ok == n ? 0 : 1;
}

// --swaprace: a SWAP_BUFFERS executed by the DS model in the VBlank clock itself (gpu3d_gxfront flush: the VBlank's
// clear and the SWAP's set in one clock). For each offset d in 0..3 the VBlank comes d clocks after the clock the
// model executes the SWAP (d = 0: the same clock, found from do_exec before the edge). Each executed SWAP must be
// taken (sw_take) and the engine must acknowledge it (swap_ack) within 2 VBlanks. Mutant GXFRONT_FLUSH_MUT: lost.
int run_swaprace()
{
    Rtl rtl;
    auto* r = rtl.m->rootp;
    u64 n_ex = 0, n_take = 0, n_ack = 0, hits = 0;
    int bad = 0;
    // one clock: vb raises vblank for it; returns whether the model executed an entry in it
    auto step = [&](bool vb) {
        rtl.m->vblank = vb;
        rtl.m->tick = rtl.cyc & 1; rtl.m->clk = 0; rtl.m->clk_2x = 0; rtl.m->eval();
        bool ex = r->gpu3d_geom__DOT__u_front__DOT__do_exec;
        if (ex) n_ex++;
        if (rtl.m->sw_take) n_take++;
        if (r->gpu3d_geom__DOT__swap_ack) n_ack++;
        rtl.cycle();
        rtl.m->vblank = 0;
        return ex;
    };
    auto idle = [&](int n) { for (int i = 0; i < n; i++) step(false); };
    const int FR = 20000;                       // clocks between VBlanks (the engine's sort of an empty list fits)
    for (int rep = 0; rep < 4; rep++)
    for (int d = 0; d <= 3; d++)
    {
        // the SWAP: written, then the clock the model executes it located
        rtl.m->io_req = 1; rtl.m->io_we = 1; rtl.m->io_be = 0xF; rtl.m->io_addr = ((0x04000540u) >> 2) & 0xFF;
        rtl.m->io_wdata = 0;
        std::vector<bool> hist;
        bool wrote = false;
        int t_ex = -1;
        for (int t = 0; t < 2000 && t_ex < 0; t++)
        {
            rtl.m->tick = rtl.cyc & 1; rtl.m->clk = 0; rtl.m->clk_2x = 0; rtl.m->eval();
            bool ex = r->gpu3d_geom__DOT__u_front__DOT__do_exec;
            bool vb = ex && d == 0;
            if (vb) { rtl.m->vblank = 1; rtl.m->eval(); hits++; }
            if (ex) { n_ex++; t_ex = t; }
            if (rtl.m->sw_take) n_take++;
            if (r->gpu3d_geom__DOT__swap_ack) n_ack++;
            bool w = rtl.m->io_req && !rtl.m->io_wait;
            rtl.cycle();
            rtl.m->vblank = 0;
            if (w) { wrote = true; rtl.m->io_req = 0; rtl.m->io_we = 0; }
        }
        rtl.m->io_req = 0; rtl.m->io_we = 0;
        if (!wrote || t_ex < 0) { printf("swaprace d %+d: the SWAP was not executed\n", d); return 2; }
        if (d > 0) { idle(d - 1); step(true); }
        // two VBlanks: the SWAP must be taken by the first VBlank at or after it and acknowledged by the engine
        idle(FR); step(true); idle(FR); step(true); idle(FR);
        bool ok = n_take == n_ex && n_ack == n_ex;
        printf("swaprace rep %d d %+d: executed %llu taken %llu acknowledged %llu (swap_n %u) %s\n", rep, d,
               (unsigned long long)n_ex, (unsigned long long)n_take, (unsigned long long)n_ack,
               (unsigned)r->gpu3d_geom__DOT__swap_n, ok ? "ok" : "LOST");
        if (!ok) { bad++; break; }
    }
    printf("swaprace: %llu same-clock hits, %s\n", (unsigned long long)hits, bad ? "FAIL" : "PASS");
    return bad ? 1 : 0;
}

// --swapmany N: N one-entry lists (SWAP_BUFFERS alone), one a VBlank, while the engine is held at the sort's SDRAW
// wait (s_draw high, the store still drawing): the takes pile up in swap_n past 15. Then s_draw drops and no VBlank
// comes; every take must be acknowledged (no take dropped). Mutant GEOM_SWAPN_MUT: the 4-bit saturating counter.
int run_swapmany(int n)
{
    Rtl rtl;
    auto* r = rtl.m->rootp;
    u64 n_ex = 0, n_take = 0, n_ack = 0, n_sod = 0;
    u32 peak = 0;
    auto step = [&](bool vb) {
        rtl.m->vblank = vb;
        rtl.m->tick = rtl.cyc & 1; rtl.m->clk = 0; rtl.m->clk_2x = 0; rtl.m->eval();
        if (r->gpu3d_geom__DOT__u_front__DOT__do_exec) n_ex++;
        if (rtl.m->sw_take) n_take++;
        if (r->gpu3d_geom__DOT__swap_ack) n_ack++;
        if (rtl.m->so_done) n_sod++;
        if (r->gpu3d_geom__DOT__swap_n > peak) peak = r->gpu3d_geom__DOT__swap_n;
        rtl.cycle();
        rtl.m->vblank = 0;
    };
    rtl.m->s_draw = 1;
    for (int f = 0; f < n; f++)
    {
        rtl.m->io_req = 1; rtl.m->io_we = 1; rtl.m->io_be = 0xF; rtl.m->io_addr = ((0x04000540u) >> 2) & 0xFF;
        rtl.m->io_wdata = 0;
        for (int t = 0; t < 2000; t++)
        {
            rtl.m->tick = rtl.cyc & 1; rtl.m->clk = 0; rtl.m->clk_2x = 0; rtl.m->eval();
            bool w = !rtl.m->io_wait;
            step(false);
            if (w) break;
        }
        rtl.m->io_req = 0; rtl.m->io_we = 0;
        for (int t = 0; t < 4000; t++) step(false);
        step(true);
        if (getenv("SWAPMANY_V")) printf("  list %d: executed %llu taken %llu swap_n %u\n", f, (unsigned long long)n_ex,
                                         (unsigned long long)n_take, (unsigned)r->gpu3d_geom__DOT__swap_n);
    }
    printf("swapmany: %d lists, executed %llu taken %llu, engine held: acknowledged %llu, swap_n %u (peak %u)\n", n,
           (unsigned long long)n_ex, (unsigned long long)n_take, (unsigned long long)n_ack,
           (unsigned)r->gpu3d_geom__DOT__swap_n, peak);
    rtl.m->s_draw = 0;
    for (long t = 0; t < (long)n * 20000 && n_ack < n_take; t++) step(false);
    for (int t = 0; t < 20000; t++) step(false);
    bool ok = n_take == (u64)n && n_ex == (u64)n && n_ack == n_take && n_sod == n_take && r->gpu3d_geom__DOT__swap_n == 0;
    printf("swapmany: released: acknowledged %llu, sorts %llu, swap_n %u: %s\n", (unsigned long long)n_ack,
           (unsigned long long)n_sod, (unsigned)r->gpu3d_geom__DOT__swap_n, ok ? "PASS" : "FAIL (a take lost)");
    return ok ? 0 : 1;
}

// --swapbusy: GXSTAT's busy bit around the VBlank that takes a swap, as a program polls it.
// 1. A list of n triangles, SWAP_BUFFERS, the VBlank: busy ends when the DS timing model's does (at most 3 clocks later), whatever n:
//    on the DS the time is the same with 0 to 2,000 triangles (gxtime swap_poly, R205). Golden Sun's title shows a frame twice, on
//    the wrong screen, when it is still set in the VBlank handler. Mutant GXGEOM_SWQ_MUT.
// 2. The same with a second list right behind the VBlank: when busy ends the engine has done that list (RAM_COUNT, I18), though its
//    sort of the first came before it. Mutant GXGEOM_SWQ2_MUT.
// 3. As 1, the VBlank as soon as the model has run the SWAP: what the engine still owes of the list does not show either.
// --boxtime FILE (boxtime_gen.py): the DS's 816 boxes, each alone and then eight at a time without a gap: GXSTAT busy's cycles against the rule
// and the DS, and the result bit
int run_boxtime(const char* path)
{
    struct Box { int g, far, m[16]; u32 w[3]; int want, ds2, res; };
    std::vector<Box> v;
    FILE* f = fopen(path, "r");
    if (!f) { printf("boxtime: no %s\n", path); return 2; }
    for (Box b; fscanf(f, "%d %d", &b.g, &b.far) == 2; v.push_back(b))
    {
        for (int& x : b.m) if (fscanf(f, "%d", &x) != 1) return 2;
        if (fscanf(f, "%u %u %u %d %d %d", &b.w[0], &b.w[1], &b.w[2], &b.want, &b.ds2, &b.res) != 6) return 2;
    }
    fclose(f);
    Rtl r;
    auto setup = [&](const Box& b) {
        r.entry(Entry{0x10, 0}); r.entry(Entry{0x15, 0}); r.entry(Entry{0x10, 2}); for (int x : b.m) r.entry(Entry{0x16, (u32)x});
        r.entry(Entry{0x29, 0x001F00C0u | (u32)b.far << 12}); r.entry(Entry{0x40, 0}); r.entry(Entry{0x41, 0});
        if (!r.wait_idle()) { printf("boxtime: not idle\n"); exit(2); }
        for (int i = 0; i < 40; i++) r.cycle();
    };
    auto busy = [&] { return (r.read(0x04000600) >> 27 & 1) != 0; };
    int done = 0;                                         // when the engine was done with the last box
    int sum = 0;                                          // the engine's sums (box_cyc: less the four cycles that the words and the start take)
    auto time = [&](size_t i, size_t n) {
        setup(v[i]);
        const u64 t0 = r.cyc + (r.cyc & 1);
        r.box_sum = 0;
        for (size_t k = 0; k < n; k++) for (u32 w : v[i + k].w) r.entry(Entry{0x70, w});
        u64 lim = r.cyc + 100000;
        while (!busy() && r.cyc < lim) r.cycle();
        while (busy() && r.cyc < lim) r.cycle();
        sum = r.box_sum; done = (int)(r.box_at - t0) / 2;
        return (int)(r.cyc - t0) / 2;
    };
    const char* off = getenv("BOXT_OFF");                 // (the bench's own cycles before the first word starts and behind the last)
    const int o = off ? atoi(off) : 0;
    double ds2 = 0, dsm = 0, sq[3] = {}; int n[3] = {}, mx[3] = {}, bad = 0, resbad = 0, diff = 0, sbad = 0, late = 0, dmax = 0, dmin = 0;
    for (size_t i = 0; i < v.size(); i++)
    {
        const Box& b = v[i];
        const int t = time(i, 1) - o, d2 = 2 * t - b.ds2, e = t - b.want, res = r.read(0x04000600) >> 1 & 1;
        sq[b.g] += d2 * d2 / 4.0; n[b.g]++; mx[b.g] = std::max(mx[b.g], abs(d2)); resbad += res != b.res;
        if (g_debug == 1) printf("B %zu %d %d\n", i, b.want, e);
        dmax = std::max(dmax, e); dmin = std::min(dmin, e); sbad += sum != b.want; late += e > 1; diff += e < -1 || t > std::max(b.want, done - o) + 4;
        ds2 += (sum - b.ds2 / 2.0) * (sum - b.ds2 / 2.0); dsm = std::max(dsm, fabs(sum - b.ds2 / 2.0));
        if ((sum != b.want || e < -1 || t > std::max(b.want, done - o) + 4) && bad++ < 8) printf("boxtime: box %zu: the engine counts %d cycles and takes %d, the rule %d, the DS %.1f\n", i, sum, t, b.want, b.ds2 / 2.0);
    }
    printf("boxtime: %zu boxes: %d sums not the rule's (against the DS: rms %.2f, at most %.1f cycles), %d wrong results\n", v.size(), sbad, sqrt(ds2 / v.size()), dsm, resbad);
    printf("boxtime: their time: %d neither the rule's nor the engine's, %d longer than the rule, the engine not done (%d to %d cycles more)\n", diff, late, dmin, dmax);
    for (int g = 0; g < 3; g++) printf("boxtime: against the DS, %s %d: rms %.2f, at most %.1f cycles\n", g == 0 ? "along the axes" : g == 1 ? "turned" : "turned, the test", n[g], sqrt(sq[g] / n[g]), mx[g] / 2.0);
    int eight = 0, off8 = 0, m8 = 0;
    for (size_t i = 0; i + 8 <= v.size(); i += 8)
    {
        bool same = true; int want = 0;
        for (int k = 0; k < 8; k++) { same &= !memcmp(v[i].m, v[i + k].m, sizeof v[i].m) && v[i].far == v[i + k].far; want += v[i + k].want; }
        if (!same) continue;
        const int e = time(i, 8) - o - want; eight++; off8 += sum != want || e < -2; m8 = std::max(m8, e);
    }
    printf("boxtime: %d times eight boxes without a gap: %d wrong sums or too short (at most %d cycles longer)\n", eight, off8, m8);
    // a clipped polygon, a box, a polygon: the box's cycles come off what is left of the first one's (the last costs what it does behind a box alone)
    auto tri = [&](u32 x) { r.entry(Entry{0x40, 0}); for (u32 w : {0u, x, 0x20u << 10}) r.entry(Entry{0x24, w}); };
    auto seq = [&](bool clipped, bool behind) {
        setup(v[0]);
        const u64 t0 = r.cyc + (r.cyc & 1);
        if (clipped) tri(0x60);
        for (u32 w : v[0].w) r.entry(Entry{0x70, w});
        if (behind) tri(0x20);
        u64 lim = r.cyc + 100000;
        while (!busy() && r.cyc < lim) r.cycle();
        while (busy() && r.cyc < lim) r.cycle();
        return (int)(r.cyc - t0) / 2;
    };
    const int cb = seq(true, false), cbp = seq(true, true), bx = seq(false, false), bp = seq(false, true), more = (cbp - cb) - (bp - bx);
    printf("boxtime: a polygon behind a box costs %d cycles, with a clipped one before the box %d\n", bp - bx, cbp - cb);
    return diff || sbad || resbad || off8 || abs(more) > 1;
}

int run_swapbusy()
{
    int bad = 0;
    long first = -1;
    for (int c = 0; c < 3; c++)
    for (int n : {0, 1, 500, 2000})
    {
        const bool two = c == 1, late = c == 2;
        Rtl rtl;
        auto* r = rtl.m->rootp;
        auto tris = [&](int k) {
            rtl.entry(Entry{0x40, 0});
            for (int i = 0; i < k; i++)
            {
                const u32 y = (u32)((i % 97) * 32 + 64);
                rtl.entry(Entry{0x24, (u32)(0x000 | y << 10)}); rtl.entry(Entry{0x24, (u32)(0x040 | y << 10)}); rtl.entry(Entry{0x24, (u32)(0x040 | (y + 40) << 10)});
            }
        };
        rtl.entry(Entry{0x10, 0}); rtl.entry(Entry{0x15, 0}); rtl.entry(Entry{0x10, 2}); rtl.entry(Entry{0x15, 0});
        rtl.entry(Entry{0x60, 0xBFFF0000u}); rtl.entry(Entry{0x29, 0x001F00C0u});
        tris(n);
        if (!late && !rtl.wait_idle()) { printf("swapbusy %d: not idle\n", n); return 2; }
        const u32 got = rtl.m->dbg_npoly;
        rtl.entry(Entry{0x50, 0});
        for (int w = 0; !rtl.m->dbg_flush && w < 4000000; w++) rtl.cycle();
        if (!late) rtl.wait_idle();
        const bool behind = !rtl.m->dbg_idle;
        rtl.swapped = false;
        rtl.m->vblank = 1; rtl.cycle(); rtl.m->vblank = 0;
        long model = -1, seen = -1, sorted = -1;
        const int n2 = 7;
        if (two) { rtl.entry(Entry{0x29, 0x001F00C0u}); tris(n2); }
        for (long t = 1; t < 400000 && (model < 0 || seen < 0 || sorted < 0); t++)
        {
            if (sorted < 0 && rtl.swapped) sorted = t;
            if (model < 0 && !((r->gpu3d_geom__DOT__gxstat >> 27) & 1)) model = t;
            if (seen < 0 && !((rtl.m->dbg_gxstat >> 27) & 1)) { seen = t; if (two && (!rtl.m->dbg_idle || rtl.m->dbg_npoly != (u32)n2)) bad++, printf("  counts %u after busy, not %d\n", rtl.m->dbg_npoly, n2); }
            rtl.cycle();
        }
        bool ok = (late || got == (u32)n) && model > 0 && seen > 0 && sorted > 0;
        if (!two) { if (first < 0) first = seen; ok = ok && seen <= model + 3 && std::labs(seen - first) <= 3; }
        printf("swapbusy %4d triangles (%u stored)%s: from the VBlank the model's busy ends at %ld, GXSTAT's at %ld, the sort at %ld clocks: %s\n", n, got,
               two ? ", a list behind it" : late ? behind ? ", the engine behind" : ", no wait" : "", model, seen, sorted, ok ? "ok" : "WRONG");
        bad += !ok;
    }
    printf("swapbusy: %s\n", bad ? "FAIL" : "PASS");
    return bad ? 1 : 0;
}

}  // namespace

// --ssload N --seed S: a save state around a waiting swap (gpu3d_gxeng PSW: its sort is done by then). The save program's own text
// (sw/savestate/ss9.c) reads and replays the engine through its window.
//  1. From the clock the model runs the SWAP to the VBlank, GXSTAT is busy every clock: the program takes no state there.
//  2. The words at the first clock GXSTAT is idle after the VBlank (its save) are those of the engine come to rest.
//  3. Loaded into another engine, itself held at a waiting swap with commands behind it, the next frames are those of the first engine, which
//     plays on without a save (not melonDS's: the random frames reach DS rules it does not have, --synth).
// (GXSTAT can be idle under a waiting swap where the SWAP ends the model's queue with time to spare, with PSW or without, as in melonDS's Run:
//  counted apart. The program looks behind a VBlank only, which has taken the swap)
namespace ss9
{
Rtl* m = nullptr;
u32 LINE = 400;                             // (clocks a line: short frames, the longest sort fits)
const u32 LINES = 263;
struct ref
{
    u32 a;
    operator u32() const
    {
        if (a == 0x04000006) { m->cycle(); return (u32)(m->cyc / LINE + 192) % LINES; }
        return m->read(a);
    }
    void operator=(u32 v) const { if (a == 0x04000F1D) m->m->ss_gxpage = v & 0x7F; else m->write(a, v); }
};
#define R8(x) (ss9::ref{(u32)(x)})
#define R16(x) (ss9::ref{(u32)(x)})
#define R32(x) (ss9::ref{(u32)(x)})
#define IO 0x04000000u
#define CTL (IO + 0xF1C)
#include "ss9_gx.h"
#undef R8
#undef R16
#undef R32
#undef IO
#undef CTL
}

// --mgap N: one matrix command on an engine at rest, then after 0 to N clocks a read of a word it changes: the old one, the new one, or another (never),
// and the clocks of the read. The DS gives the new clip matrix at once (gxread v1, now_*; gxlatency v4), the old vector matrix right behind a MTX_MULT_3x3
int run_mgap(int n)
{
    struct T { const char* name; u8 cmd; std::vector<u32> p; } ts[] = {
        { "MTX_IDENTITY", 0x15, {0} }, { "MTX_SCALE", 0x1B, {0x2000, 0x3000, 0x1800} }, { "MTX_TRANS", 0x1C, {0x1000, 0x2000, 0x800} },
        { "MTX_MULT_3x3", 0x1A, {0xDDB, 0x800, 0, 0xFFFFF800, 0xDDB, 0, 0, 0, 0x1000} },
        { "MTX_LOAD_4x4", 0x16, {0x700, 0, 0, 0, 0, 0x900, 0, 0, 0, 0, 0xA00, 0, 0x100, 0x200, 0x300, 0x1000} },
        { "MTX_MULT_4x4", 0x18, {0x1700, 0, 0, 0, 0, 0x900, 0, 0, 0, 0, 0xA00, 0, 0x100, 0x200, 0x300, 0x1000} } };
    const u32 base[16] = {0x1234, 0x100, 0, 0, 0x80, 0x1100, 0, 0, 0, 0, 0x1080, 0, 0x40, 0x50, 0x60, 0x1000};
    int bad = 0; auto r = std::make_unique<Rtl>();
    auto cmd = [&](u8 c, const u32* p, size_t k) { for (size_t i = 0; i < (k ? k : 1); i++) r->write(0x04000400 + 4 * c, k ? p[i] : 0); };
    for (auto& t : ts) for (u32 ad : {0x04000640u, 0x04000670u, 0x04000680u})
    {
        std::string seen; int first_new = -1, last_old = -1; u64 most = 0, least = ~0ull; u32 vo = 0, vn = 0;
        for (int g = 0; g <= n; g++)
        {
            u32 m = 2; cmd(0x10, &m, 1); cmd(0x16, base, 16); if (!r->wait_idle()) return 2;
            for (int i = g & 1; i; i--) r->cycle();                                       // (both halves of the engine's step)
            vo = r->read(ad); r->wait_idle();
            cmd(t.cmd, t.p.data(), t.p.size()); for (int i = 0; i < g; i++) r->cycle();
            u64 c0 = r->cyc; const u32 v = r->read(ad); const u64 d = r->cyc - c0; if (!r->wait_idle()) return 2;
            vn = r->read(ad); most = std::max(most, d); least = std::min(least, d);
            if (vo == vn) continue;
            if (v == vn) { if (first_new < 0) first_new = g; } else if (v == vo) last_old = g; else { bad++; printf("mgap: %s %08X gap %d: %08X, old %08X new %08X\n", t.name, ad, g, v, vo, vn); }
        }
        printf("mgap %-12s %08X %s, old up to a gap of %d, new from %d on; a read %llu to %llu clocks\n", t.name, ad, vo == vn ? "(not changed)" : "", last_old, first_new, (unsigned long long)least, (unsigned long long)most);
    }
    return bad ? 2 : 0;
}

int run_ssload(int n, u32 seed0, bool verbose)
{
    const u32 MASK = 0x09FF0000;            // (ss9.c gx_idle)
    const bool tw = getenv("SSLOAD_TW"), vw = getenv("SSLOAD_VW");     // (the engine at rest behind each test, before each VBlank)
    u64 n_skip = 0, n_poly = 0, n_early = 0, n_wait = 0, n_sorted = 0, n_late = 0, n_queued = 0, n_two = 0, n_frames = 0;
    int bad = 0, done = 0;
    auto used = [](u32 i) { return i < 0x40 || (i >= 0xB0 && i < 0xD0) || i == 0xD0 || i == 0xD2 || i == 0xD4 || i == 0xD6 || i == 0xD7 || i == 0xDD ||
        i == 0xE1 || (i >= 0x100 && i < 0x140) || (i >= 0x158 && i < 0x164) || (i >= 0x167 && i < 0x16B) || (i >= 0x180 && i < 0x200) ||
        (i >= 0x400 && i < 0x7F0); };
    std::mt19937 rng(seed0);
    auto say = [&](const char* m, int f) { if (verbose) { printf("ssload: "); printf(m, f); printf("\n"); fflush(stdout); } };
    // the wait for a VBlank from the clock the model has run the SWAP; busy every clock
    auto held = [&](Rtl& r, u32 wait, bool chk) {
        for (u64 w = 0; !r.m->dbg_flush; w++) { r.cycle(); if (w > 50000000) { printf("ssload: no flush\n"); return false; } }
        if (vw && !wait) wait = 1;
        for (u32 i = 0; i < wait; i++)
        {
            r.m->clk = 0; r.m->tick = r.cyc & 1; r.m->eval();
            if (vw && i + 1 == wait && !r.m->dbg_idle) wait++;
            if (chk && !(r.m->dbg_gxstat & MASK) && !r.m->rootp->gpu3d_geom__DOT__u_front__DOT__busy) { n_early++; chk = false; }
            if (chk && !(r.m->dbg_gxstat & MASK)) { if (bad++ < 8) printf("ssload: GXSTAT %08X idle, %u clocks into the wait\n", (u32)r.m->dbg_gxstat, i); return true; }
            n_wait += chk; r.cycle();
        }
        return true;
    };
    auto pulse = [](Rtl& r) { r.swapped = false; r.m->vblank = 1; r.cycle(); r.m->vblank = 0; };
    auto taken = [](Rtl& r) { for (u64 w = 0; !r.swapped; w++) { r.cycle(); if (w > 1000000) { printf("ssload: no swap\n"); return false; } } return true; };
    auto pick = [&]() -> u32 { switch (rng() % 4) { case 0: return 0; case 1: return rng() % 2000; case 2: return rng() % 20000; default: return 40000; } };
    for (int it = 0; it < n; it++)
    {
        const u32 seed = seed0 + it;
        int bad0 = bad;
        Golden gd; g_sws_prev = 0;
        auto a = std::make_unique<Rtl>(), b = std::make_unique<Rtl>();
        Gen ga(seed), gb(seed + 100000);
        const bool fl = g_fill >= 0 && g_fillss;         // (the state's option; the loading core has the other one)
        a->m->fill = fl && g_fill; b->m->fill = fl && !g_fill;
        u32 dot = 0x7FFF;
        auto put = [&](Rtl& r, Rtl* r2 = nullptr) {
            for (auto [ad, v] : ga.w) { r.write(ad, v); if (r2) r2->write(ad, v); gd.g->Write32(ad, v); if (!drain(gd)) return false; if (ad == 0x04000610) dot = v;
                const u32 c = ad >= 0x04000440 && ad < 0x040005CC ? (ad & 0x1FC) >> 2 : 0;
                if (tw && c >= 0x70 && c <= 0x72 && !gd.g->ExecParamCount && !r.wait_idle()) return false; }
            return true; };
        // the game that is saved: frames until one ends without a part of a command (a state cannot keep one)
        std::vector<u32> rf(0x800), rf2(0x800); u32 gxstat = 0; bool skip = false;
        for (int f = 0;; f++)
        {
            if (f == 6) { skip = true; break; }          // (longer random runs leave the clip unit's number range)
            ga.w.clear(); ga.frame();
            say("a: frame %d", f);
            if (!put(*a)) return 2;
            u32 wait = pick();
            if (!held(*a, wait, true)) return 2;
            if (a->m->dbg_idle) n_sorted++; else n_late++;
            ds_vblank(gd.g);
            pulse(*a);
            for (int i = 0; i < 2; i++) a->cycle();
            ss9::m = a.get();
            const bool last = f >= 1 && !gd.g->ExecParamCount;
            if (last)
            {
                ss9::gx_wait();
                gxstat = a->read(0x04000600);
                for (u32 i = 0; i < 0x800; i++) if (used(i)) rf[i] = ss9::gx(i);
                a->m->ss_gxpage = 0;
            }
            if (!a->swapped && !taken(*a)) return 2;
            if (!a->wait_idle()) return 2;
            gd.g->DispCnt &= ~(1u << 13); a->ovf = false;
            a->recs.clear(); a->order.assign(2048, -1);
            if (!last) continue;
            for (u32 i = 0; i < 0x800; i++) if (used(i)) rf2[i] = ss9::gx(i);
            a->m->ss_gxpage = 0;
            for (u32 i = 0; i < 0x800; i++) if (rf[i] != rf2[i] && bad++ < 8) printf("ssload seed %u: word %03X %08X at the save, %08X at rest\n", seed, i, rf[i], rf2[i]);
            break;
        }
        if (skip) { n_skip++; continue; }
        if (getenv("SSLOAD_MUT")) rf[strtoul(getenv("SSLOAD_MUT"), 0, 16)] ^= 8;       // (a planted bug: one word of the state wrong)
        if (fl) a->m->fill = !g_fill;                    // (the game that plays on: the other option from its next swap)
        // the game that is thrown away
        for (int f = 0; f < 2; f++)
        {
            gb.w.clear(); gb.frame();
            say("b: its own frame %d", f);
            for (auto [ad, v] : gb.w) b->write(ad, v);
            if (!held(*b, 0, false)) return 2;
            if (f == 0) { pulse(*b); if (!taken(*b)) return 2; continue; }
            if (!held(*b, pick(), true)) return 2;
        }
        if (rng() % 2)                      // more behind the waiting swap, sometimes a second one, sometimes a part of a command last
        {
            gb.w.clear(); gb.frame(); u32 k = rng() % 100;
            if (k > gb.w.size()) k = gb.w.size();
            for (u32 i = 0; i < k; i++) b->write(gb.w[i].first, gb.w[i].second);
            if (rng() % 2) { b->write(0x04000540, rng() & 3); n_two++; }
            for (u32 i = rng() % 3; i; i--) b->write(0x04000458, rng());
            n_queued++;
        }
        ss9::m = b.get();
        b->cyc += ss9::LINE * ss9::LINES - b->cyc % (ss9::LINE * ss9::LINES) + 2 * (1 + rng() % 20000);     // (mid-frame)
        b->vb_per = ss9::LINE * ss9::LINES;
        say("b: gx_clear %d", 0);
        ss9::gx_clear();
        say("b: gx_replay %d", 0);
        ss9::gx_replay(rf.data(), gxstat);
        b->vb_per = 0; b->m->ss_gxpage = 0;
        b->write(0x04000600, gxstat & 0xC0000000); b->write(0x04000610, dot);
        if (!b->wait_idle()) { printf("ssload seed %u: not idle after the load\n", seed); return 2; }
        b->recs.clear(); b->order.assign(2048, -1); b->ovf = false;
        auto words = [&](const char* m, int f) {         // (-v: where the two engines' register files differ, at rest)
            if (!verbose) return;
            say(m, f); int k = 0;
            for (u32 i = 0; i < 0x800; i++) if (used(i) && i != 0x20F)
            {
                ss9::m = a.get(); const u32 x = ss9::gx(i); ss9::m = b.get(); const u32 y = ss9::gx(i);
                if (x != y && k++ < 40) printf("   word %03X: %08X, loaded %08X\n", i, x, y);
            }
            a->m->ss_gxpage = b->m->ss_gxpage = 0;
            printf("   %d words differ; GXSTAT %08X, %08X; CurVertex.. zdot %08X, %08X\n", k, (u32)a->m->dbg_gxstat, (u32)b->m->dbg_gxstat, (u32)a->read(0x04000610), (u32)b->read(0x04000610));
        };
        words("after the load %d", 0);
        // the clip and vector matrix right after the load, before any command: as a game reads them, and as a save reads the register file (its page is set
        // before each word and taken back after it), in both engines. SSLOAD_NOPAGE: the page not taken back (a planted fault of the check itself)
        for (u32 k = 0; k < 25; k++)
        {
            const u32 ad = k < 16 ? 0x04000640 + 4 * k : 0x04000680 + 4 * (k - 16), w = k < 16 ? 0x40 + k : 0x20 + (k - 16) + (k - 16) / 3;
            u32 v[4]; int j = 0;
            for (Rtl* r : {a.get(), b.get()}) { v[j++] = r->read(ad); ss9::m = r; v[j++] = ss9::gx(w); if (!getenv("SSLOAD_NOPAGE")) r->m->ss_gxpage = 0; }
            if ((v[0] != v[1] || v[2] != v[3] || v[0] != v[2]) && bad++ < 8)
                printf("ssload seed %u: matrix word %u after the load: %08X, register file %08X; loaded %08X, %08X\n", seed, k, v[0], v[1], v[2], v[3]);
        }
        // the loaded game goes on (a vertex's colour, texture coordinate and place are not in a state: sent first)
        for (int f = 0; f < 3; f++)
        {
            ga.w.clear();
            if (!f) { ga.cmd(0x40, {0}); ga.cmd(0x20, {0x1234}); ga.cmd(0x22, {0x00100020}); ga.cmd(0x23, {0x00200010, 0x30}); }
            ga.frame();
            say("both: frame %d", f);
            if (!put(*b, a.get())) return 2;
            say("both: written %d", f);
            for (Rtl* r : {a.get(), b.get()})
            {
                say(r == b.get() ? "b: to its swap %d" : "a: to its swap %d", f);
                if (!held(*r, pick(), r == b.get())) return 2;
                pulse(*r);
                if (!taken(*r) || !r->wait_idle()) return 2;
            }
            ds_vblank(gd.g);
            std::string why;
            const bool cmp = !fl || f;              // (a's list 0 was made before the option changed)
            if (cmp && a->so_n != b->so_n) why = "count";
            for (int i = 0; cmp && i < a->so_n && why.empty(); i++)
            {
                const auto ra = a->recs.find(a->order[i]), rb = b->recs.find(b->order[i]);
                if (ra == a->recs.end() || rb == b->recs.end()) why = "a missing record";
                else if (memcmp(ra->second.h, rb->second.h, sizeof ra->second.h)) why = "a header";
                else if (ra->second.v != rb->second.v) why = "a vertex";
                n_poly++;
            }
            for (u32 k = 0; k < 25 && why.empty(); k++)
            {
                const u32 ad = k < 16 ? 0x04000640 + 4 * k : 0x04000680 + 4 * (k - 16);
                if (a->read(ad) != b->read(ad)) why = "a matrix";
            }
            words("after frame %d", f);
            if (!why.empty()) { bad++; printf("ssload seed %u: frame %d after the load: %s (%d polygons, %d)\n", seed, f, why.c_str(), a->so_n, b->so_n); }
            for (Rtl* r : {a.get(), b.get()}) { r->recs.clear(); r->order.assign(2048, -1); r->ovf = false; }
            n_frames++;
        }
        done++;
        if (bad != bad0) printf("ssload seed %u: %d faults\n", seed, bad - bad0);
    }
    printf("ssload: %d loads, %llu frames after them; %llu clocks of waiting swaps, %llu at rest by the VBlank, %llu still at work; "
           "%llu loads with commands behind the swap, %llu with a second swap; %llu polygons compared; %llu waits idle by the model; %llu seeds without a place to save; %d faults: %s\n", done, (unsigned long long)n_frames,
           (unsigned long long)n_wait, (unsigned long long)n_sorted, (unsigned long long)n_late, (unsigned long long)n_queued,
           (unsigned long long)n_two, (unsigned long long)n_poly, (unsigned long long)n_early, (unsigned long long)n_skip, bad, bad ? "FAIL" : "PASS");
    return bad ? 2 : 0;
}

// --ssptr ROUNDS: the save states' program and the matrix stacks (sw/savestate/ss9.c gx_clear, gx_replay). Every pair of a saved and a loaded engine's
// pointer among nine, with the saved error bit, and both engines' projection pointers, in every combination over 8 rounds: after the load all 32
// stored position and vector matrices, the projection's and the texture's, the current ones, the pointers in the front and in the engine, and
// GXSTAT are the saved engine's
int run_ssptr(int rounds, u32 seed)
{
    static const u32 P[] = {0, 1, 5, 30, 31, 32, 45, 62, 63};
    setvbuf(stdout, nullptr, _IOLBF, 0); ss9::LINE = 40;        // (no lists here: short frames)
    std::mt19937 rng(seed);
    auto a = std::make_unique<Rtl>(), b = std::make_unique<Rtl>();
    auto psp = [](Rtl& r) -> u32 { return r.m->rootp->gpu3d_geom__DOT__u_front__DOT__psp; };
    auto idle = [](Rtl& r) { if (!r.wait_idle()) { printf("ssptr: not idle\n"); exit(2); } };
    auto setup = [&](Rtl& r, u32 want, bool err, bool proj) {
        auto mode = [&](u32 m) { r.write(0x04000440, m); };
        auto load = [&](u32 m) { mode(m); for (int i = 0; i < 16; i++) r.write(0x04000458, (rng() & 0x3FFF) - 0x2000); };
        for (u32 i = 0; i < 32; i++) { load(2); load(1); r.write(0x0400044C, i); }
        idle(r); r.write(0x04000448, (psp(r) - want) & 63); idle(r); r.write(0x04000600, 0x8000); idle(r);
        load(3); r.write(0x0400044C, 0); load(0); r.write(0x0400044C, 0); if (proj) r.write(0x04000444, 0);
        if (err) { mode(1); r.write(0x04000450, 31); }
        load(0); load(2); load(1); load(3); mode(rng() & 3); idle(r);
    };
    int n = 0, bad = 0; u64 words = 0;
    for (int round = 0; round < rounds; round++)
        for (u32 ps : P) for (u32 pl : P)
        {
            const u32 k = round + seed + ps + pl; const bool err = k & 1, js = k & 2, jl = k & 4;
            setup(*a, ps, err, js); setup(*b, pl, rng() & 1, jl);
            std::vector<u32> rf(0x800);
            ss9::m = a.get(); const u32 gxstat = a->read(0x04000600);
            for (u32 i = 0; i < 0x800; i++) rf[i] = i >= 0x260 && i < 0x278 ? 0 : ss9::gx(i);
            a->m->ss_gxpage = 0;
            ss9::m = b.get(); b->vb_per = ss9::LINE * ss9::LINES;
            ss9::gx_clear(); ss9::gx_replay(rf.data(), gxstat);
            b->vb_per = 0; b->m->ss_gxpage = 0; idle(*b);
            b->write(0x04000600, gxstat & 0xC0000000); idle(*b);
            std::string why; int k2 = 0;
            auto cmp = [&](const char* w, u32 i, u32 x, u32 y) { words++; if (x != y && k2++ < 3) { char t[96]; snprintf(t, sizeof t, " %s %03X %08X, loaded %08X;", w, i, x, y); why += t; } };
            for (u32 i = 0; i < 0x800; i++) if (i < 0x40 || (i >= 0xB0 && i < 0xD0) || i == 0xD0 || i == 0xD7 || i >= 0x400) { const u32 y = ss9::gx(i); cmp("word", i, rf[i], y); }
            b->m->ss_gxpage = 0;
            cmp("the front's pointer", 0, psp(*a), psp(*b));
            cmp("GXSTAT", 0, gxstat, b->read(0x04000600));
            if (psp(*a) != ps) { why += " (the setup's pointer is wrong)"; k2++; }
            for (u32 i = 0; i < 25; i++) { const u32 ad = i < 16 ? 0x04000640 + 4 * i : 0x04000680 + 4 * (i - 16); cmp("result", ad & 0xFFF, a->read(ad), b->read(ad)); }
            n++;
            if (n % 81 == 0) printf("ssptr: %d loads so far, %d wrong\n", n, bad + !!k2);
            if (k2 && bad++ < 12) printf("ssptr: saved pointer %u, loaded engine's %u, error %d, projection %d <- %d: %d words wrong:%s\n", ps, pl, err, js, jl, k2, why.c_str());
        }
    printf("ssptr: %d loads, %llu words compared, %d loads wrong: %s\n", n, (unsigned long long)words, bad, bad ? "FAIL" : "PASS");
    return bad ? 2 : 0;
}

int main(int argc, char** argv)
{
    int ssload = 0, mgap = 0;
    Verilated::commandArgs(argc, argv);
#if defined(GEOM_CHEAP) && GEOM_CHEAP
    // the RTL has GX cheap timing (gpu3d_gxfront CHEAP): melonDS gets the same table (gx-timing.patch's
    // GX_CHEAP), from this repository unless the environment names one. gx-cheap-table-rtl.txt is what the RTL
    // charges: gx-cheap-table-full.txt without the matrix-mode rows, which the RTL does not follow
    if (!getenv("GX_CHEAP")) {
        std::string root = __FILE__;
        root = root.substr(0, root.rfind("/sim/gpu3d/"));
        setenv("GX_CHEAP", (root + "/tools/melonds-census/gx-cheap-table-rtl.txt").c_str(), 1);
    }
#endif
    const char* trace = nullptr;
    const char* rwlog = nullptr;
    int synth = 0;
    u32 seed = 1;
    int frames = 0;
    bool verbose = false;
    for (int a = 1; a < argc; a++)
    {
        if (!strcmp(argv[a], "--trace") && a + 1 < argc) trace = argv[++a];
        else if (!strcmp(argv[a], "--frames") && a + 1 < argc) frames = atoi(argv[++a]);
        else if (!strcmp(argv[a], "-v")) verbose = true;
        else if (!strcmp(argv[a], "--order")) g_order_dump = true;
        else if (!strcmp(argv[a], "--dstime") && a + 1 < argc) g_dstime = argv[++a];
        else if (!strcmp(argv[a], "--prof")) g_prof = true;
        else if (!strcmp(argv[a], "--prof-dump") && a + 1 < argc) { g_prof = true; g_prof_dump = argv[++a]; }
        else if (!strcmp(argv[a], "--pct") && a + 1 < argc) { g_prof = true; g_pct = argv[++a]; }
        else if (!strcmp(argv[a], "--clog") && a + 1 < argc) { g_prof = true; g_clog = argv[++a]; }
        else if (!strcmp(argv[a], "--luprof")) { g_prof = true; g_luprof = true; }
        else if (!strcmp(argv[a], "--prof-frames") && a + 2 < argc) { g_prof = true; g_prof_from = atoi(argv[++a]); g_prof_to = atoi(argv[++a]); }
        else if (!strcmp(argv[a], "--fstat")) g_fstat = true;
        else if (!strcmp(argv[a], "--podump") && a + 1 < argc) g_podump = fopen(argv[++a], "w");
        else if (!strcmp(argv[a], "--rfw") && a + 1 < argc) g_rfw = atoll(argv[++a]);
        else if (!strcmp(argv[a], "--trc") && a + 2 < argc) { g_tr_from = atoll(argv[++a]); g_tr_to = atoll(argv[++a]); }
        else if (!strcmp(argv[a], "--debug") && a + 1 < argc) g_debug = atoi(argv[++a]);
        else if (!strcmp(argv[a], "--lock")) g_lock = true;
        else if (!strcmp(argv[a], "--gap") && a + 1 < argc) g_gap = atoi(argv[++a]);
        else if (!strcmp(argv[a], "--gseed") && a + 1 < argc) g_gseed = atoi(argv[++a]);
        else if (!strcmp(argv[a], "--packed")) g_packed = true;
        else if (!strcmp(argv[a], "--rwlog") && a + 1 < argc) rwlog = argv[++a];
        else if (!strcmp(argv[a], "--rwall")) g_rwall = true;
        else if (!strcmp(argv[a], "--rwprobe") && a + 2 < argc) { g_rwp_from = atoll(argv[++a]); g_rwp_to = atoll(argv[++a]); }
        else if (!strcmp(argv[a], "--poready") && a + 1 < argc) g_pobusy = atoi(argv[++a]);
        else if (!strcmp(argv[a], "--postall") && a + 2 < argc) { g_postall = atoi(argv[++a]); g_popct = atoi(argv[++a]); }
        else if (!strcmp(argv[a], "--pofin")) g_pofin = true;
        else if (!strcmp(argv[a], "--mread") && a + 1 < argc) g_mread = atoi(argv[++a]);
        else if (!strcmp(argv[a], "--mpoll")) g_mpoll = true;
        else if (!strcmp(argv[a], "--swapbusy")) return run_swapbusy();
        else if (!strcmp(argv[a], "--boxtime") && a + 1 < argc) return run_boxtime(argv[a + 1]);
        else if (!strcmp(argv[a], "--lockframe") && a + 1 < argc) { g_lock = true; g_lockframe = atoi(argv[++a]); }
        else if (!strcmp(argv[a], "--synth") && a + 1 < argc) synth = atoi(argv[++a]);
        else if (!strcmp(argv[a], "--seed") && a + 1 < argc) seed = atoi(argv[++a]);
        else if (!strcmp(argv[a], "--timing") && a + 1 < argc) g_timing = atoi(argv[++a]);
        else if (!strcmp(argv[a], "--swords")) g_swords = true;
        else if (!strcmp(argv[a], "--gxcost")) return run_gxcost();
        else if (!strcmp(argv[a], "--gxtime") && a + 1 < argc) return run_gxtime(argv[a + 1], a + 2 < argc ? argv[a + 2] : nullptr);
        else if (!strcmp(argv[a], "--swsold")) g_swsold = true;
        else if (!strcmp(argv[a], "--fillmid")) g_fillmid = true;
        else if (!strcmp(argv[a], "--fills") && a + 1 < argc) g_fills = atoi(argv[++a]);
        else if (!strcmp(argv[a], "--fill") && a + 1 < argc) { g_fill = atoi(argv[++a]); g_fillss = true; }
        else if (!strcmp(argv[a], "--swaprace")) return run_swaprace();
        else if (!strcmp(argv[a], "--mgap") && a + 1 < argc) mgap = atoi(argv[++a]);
        else if (!strcmp(argv[a], "--ssload") && a + 1 < argc) ssload = atoi(argv[++a]);
        else if (!strcmp(argv[a], "--ssptr") && a + 1 < argc) return run_ssptr(atoi(argv[++a]), seed);
        else if (!strcmp(argv[a], "--swapmany") && a + 1 < argc) return run_swapmany(atoi(argv[++a]));
        else if (!strcmp(argv[a], "--wild")) g_wild = true;
        else if (!strcmp(argv[a], "--edge")) g_edge = true;
        else if (!strcmp(argv[a], "--counts")) g_counts = true;
        else if (!strcmp(argv[a], "--polylog") && a + 2 < argc) { g_plog_from = strtoull(argv[++a], 0, 0); g_plog_to = strtoull(argv[++a], 0, 0); }
        else if (!strcmp(argv[a], "--pops") && a + 2 < argc) { g_from = atoll(argv[++a]); g_to = atoll(argv[++a]); }
    }
    if (rwlog) return run_rwlog(rwlog);
    if (g_dstime) return run_dstime(g_dstime, frames);
    if (trace) return run_trace(trace, frames, verbose);
    if (g_timing) return run_timing(g_timing, seed);
    if (mgap) return run_mgap(mgap);
    if (ssload) return run_ssload(ssload, seed, verbose);
    if (synth) return run_synth(synth, seed, verbose);
    fprintf(stderr, "usage: tb_geom --trace gx.bin [--frames N] [-v]\n");
    return 1;
}
