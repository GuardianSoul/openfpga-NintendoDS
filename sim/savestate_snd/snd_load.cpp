// The save states' program and the sound engine (snd_load.sh): the parts of sw/savestate/ss7.c that stop the old sound and bring a
// state's back (fns.h, block.h, cut from the source), run on rtl/sound/sound.sv behind an "old game" that left loud channels and running captures.
//   1 a state whose 16 channels are off with the hold bit: silent after the load, whatever the step's phase and the bus's pace
//   2 a state with channels and captures that run: every register reads as after the same load on an engine out of reset, and every
//     output step and captured word is the same
//   3 no capture writes memory between the block's first access and the state's own SOUNDCAPCNT
#include "Vsound.h"
#include "verilated.h"
#include <algorithm>
#include <cstdio>
#include <cstdint>
#include <random>
#include <vector>
#include <utility>
typedef uint8_t u8; typedef uint16_t u16; typedef uint32_t u32; typedef uint64_t u64;
static const u32 IO = 0x04000000; enum { STEP = 2048 };             // clocks of 67 MHz a step
enum { GO_SAVE = 1, GO_LOAD = 2 };
struct Eng
{
    Vsound* m = new Vsound; u64 cyc = 0; long long at = -1; std::vector<std::pair<u32, u32>> cap; std::vector<u32> out;
    Eng() { m->ce = 1; m->rst = 1; m->power = 1; m->tick = 0; m->reg_req = 0; m->mem_ack = 0; m->mem_rvalid = 0; for (int i = 0; i < 6; i++) clk(); m->rst = 0; while (cyc < 4 * STEP) clk(); cap.clear(); out.clear(); }
    ~Eng() { m->final(); delete m; }
    static u32 mem(u32 a) { return a >= 0x02300000 ? a * 0x9E3779B1u ^ a >> 3 : 0x70007000; }      // the state's samples; the old game's
    void clk()
    {
        m->clk = 0; m->tick = cyc % STEP == 0;
        if (m->mem_req && at < 0) at = (long long)cyc + 20;
        bool a = m->mem_req && at <= (long long)cyc; m->mem_ack = a; m->mem_rvalid = a && !m->mem_we; m->mem_rdata = mem(m->mem_addr << 2);
        if (a) at = -1;
        m->eval(); if (a && m->mem_we) cap.push_back({m->mem_addr << 2, m->mem_wdata});
        m->clk = 1; m->eval(); cyc++;
        if (m->out_valid) out.push_back((u32)(u16)m->out_l << 16 | (u16)m->out_r);
    }
    void run(u64 n) { while (n--) clk(); }
    u32 reg(bool we, int bits, u32 a, u32 v)
    {
        m->reg_req = 1; m->reg_we = we; m->reg_size = bits >> 4; m->reg_addr = a - 0x04000400; m->reg_wdata = bits == 32 ? v : v << ((a & (bits == 8 ? 3 : 2)) * 8);
        for (int i = 0; i < 20000; i++) { clk(); if (m->reg_ack) { u32 r = m->reg_rdata; m->reg_req = 0; clk(); return r; } }
        puts("FAIL: a register access without an answer"); exit(1);
    }
};
// ---- what the program sees
static Eng* E; static u32 slot, gap; static u64 t_next; static u8 SHB[0x600]; struct St { u32 go; u32 snd[16], pos[16]; } SS; static St* const S = &SS;
static std::vector<std::pair<u32, u32>> acc;            // its writes (address with the size in the top bits, value)
static size_t cap_off;                                  // captured words as its first access came; the state's SOUNDCAPCNT ends the watch
static bool watch; static u32 cap_in;
static u64 t0_at; static bool t0_on;                      // ARM7 timer 0, 1,024 clocks of 33 MHz a count
struct Reg
{
    u32 a; int w;
    operator u32() const
    {
        if (slot) { while (E->cyc < t_next) E->clk(); t_next = E->cyc + slot; } else E->run(gap + 4);
        if (a == IO + 0x100) return t0_on ? (E->cyc - t0_at) / STEP & 0xFFFF : 0;
        return a - 0x04000400 < 0x120 ? E->reg(false, w, a, 0) : 0;
    }
    const Reg& operator=(u32 v) const
    {
        if (slot) while (E->cyc < t_next) E->clk();     // (accesses at fixed times: two engines then see the same steps)
        else E->run(gap);
        t_next = E->cyc + slot;
        if (a == IO + 0x508 && acc.size() > 16 && watch && v) { cap_in = E->cap.size() - cap_off; watch = false; }
        acc.push_back({a | (u32)w << 26, v});
        if (a == IO + 0x102 && !v) t0_on = false;
        if (a == IO + 0x100 && w == 32) { t0_on = v >> 23 & 1; t0_at = E->cyc; }
        if (a - 0x04000400 < 0x120) E->reg(true, w, a, v);
        return *this;
    }
};
#define R32(a) (Reg{(u32)(a), 32})
#define R16(a) (Reg{(u32)(a), 16})
static u32 sh16(u32 a) { return SHB[a] | SHB[a + 1] << 8; } static u32 sh32(u32 a) { return sh16(a) | sh16(a + 2) << 16; }
static void b16(u32 a) { R16(IO + a) = sh16(a); }
static void b32(u32 a) { R32(IO + a) = sh32(a); }
#include "fns.h"
static void block(bool stop)          // (stop: with the old game's channels first, as the program does before the ARM9 reads the state)
{
    if (stop)
    {
        St n = SS; for (u32 c = 0; c < 16; c++) S->snd[c] = R32(IO + 0x400 + 16 * c);
        R16(IO + 0x500) = 0; R16(IO + 0x508) = 0; places(); SS = n;
    }
    else { R16(IO + 0x508) = 0; }

#include "block.h"
}
static void put(u32 a, u32 v, int n) { for (int i = 0; i < n; i++) SHB[a + i] = v >> 8 * i; }
static u32 cnt(u32 vol, bool hold, u32 pan, u32 rep, u32 fmt, bool on) { return vol | (hold ? 0x8000u : 0) | pan << 16 | rep << 27 | fmt << 29 | (on ? 1u << 31 : 0); }
// the old game: 16 loud channels (loops, some stopped by hand with the hold bit, some one-shots that ended) and both captures
static void old_game(Eng& e)
{
    e.reg(true, 16, IO + 0x500, 0x807F); e.reg(true, 16, IO + 0x504, 0x200);
    for (u32 c = 0; c < 16; c++)
    {
        u32 b = IO + 0x400 + 16 * c; e.reg(true, 32, b + 4, 0x02100000 + c * 0x1000); e.reg(true, 32, b + 8, 0xFE00 - 7 * c); e.reg(true, 32, b + 12, c % 4 == 3 ? 4 : 0x100);
        e.reg(true, 32, b, cnt(127, c & 1, c % 3 * 60, c % 4 == 3 ? 2 : 1, 1, true));
    }
    e.reg(true, 32, IO + 0x510, 0x02200000); e.reg(true, 16, IO + 0x514, 64); e.reg(true, 32, IO + 0x518, 0x02210000); e.reg(true, 16, IO + 0x51C, 9);
    e.reg(true, 16, IO + 0x508, 0x8880);
    e.run(41 * STEP);
    for (u32 c = 0; c < 16; c += 5) { u32 b = IO + 0x400 + 16 * c; e.reg(true, 32, b, (e.reg(false, 32, b, 0) & 0x7FFFFFFF) | 0x8000); }
    e.run(4 * STEP);
}
static int bad = 0;
static void chk(bool ok, const char* s) { if (!ok && bad++ < 12) printf("  %s\n", s); }
int main(int argc, char** argv)
{
    Verilated::commandArgs(argc, argv); char t[200]; SS.go = GO_LOAD;
    // 1
    u32 n1 = 0, left = 0, worst = 0, loud = 0;
    for (u32 g : {0u, 4u, 12u, 40u}) for (u32 ph = 0; ph < STEP; ph += 128)
    {
        Eng e; old_game(e); if (e.out.back()) loud++;
        e.reg(true, 16, IO + 0x500, 0); e.run(3 * STEP + ph);
        put(0x500, 0x807F, 2); put(0x504, 0x200, 2); put(0x508, 0, 2);
        for (u32 c = 0; c < 16; c++) { put(0x404 + 16 * c, 0x02300000, 4); put(0x408 + 16 * c, 0xFE00, 4); put(0x40C + 16 * c, 0x100, 4); SS.snd[c] = cnt(127, true, 64, 1, 1, false); }
        E = &e; slot = 0; gap = g; acc.clear(); watch = false;
        block(ph >> 7 & 1); e.out.clear(); e.run(6 * STEP);
        u32 w = 0; for (size_t i = 2; i < e.out.size(); i++) { int l = (int16_t)(e.out[i] >> 16), r = (int16_t)e.out[i]; w = std::max(w, (u32)std::max(abs(l), abs(r))); }
        n1++; if (w) left++; worst = std::max(worst, w);
        chk(e.out.size() >= 5, "no output");
    }
    snprintf(t, sizeof t, "a held state: %u of %u loads leave a level from before, up to %u", left, n1, worst); chk(!left && loud == n1, t);
    printf("held: %u loads behind a loud game (%u loud), %u with a level left, the largest %u\n", n1, loud, left, worst);
    // 2, 3
    u32 n2 = 0, d_reg = 0, d_out = 0, d_cap = 0, wr = 0, caps = 0, nz = 0; std::mt19937 r(7);
    for (u32 k = 0; k < 24; k++)
    {
        put(0x500, 0x8000 | (r() & 0x3F7F), 2); put(0x504, r() & 0x3FF, 2);
        for (u32 c = 0; c < 16; c++)
        {
            u32 rep = 1 + r() % 2, on = r() % 4 != 0;
            put(0x404 + 16 * c, 0x02300000 + (r() % 0x8000) * 4, 4); put(0x408 + 16 * c, (0x10000 - 64 - r() % 0x1000) | (r() % 32) << 16, 4); put(0x40C + 16 * c, 1 + r() % 200, 4);
            SS.snd[c] = cnt(r() % 128, r() % 2, r() % 128, rep, r() % 4, on) | (r() % 4) << 8 | (r() % 8) << 24;
        }
        for (u32 c = 0; c < 2; c++) { put(0x510 + 8 * c, 0x02280000 + c * 0x10000, 4); put(0x514 + 8 * c, 1 + r() % 50, 2); }
        put(0x508, (r() & 0x0F0F) | (k % 3 ? 0x8080 : 0), 2);
        std::vector<u32> o[2], g[2]; std::vector<std::pair<u32, u32>> c[2];
        for (int f = 0; f < 2; f++)
        {
            Eng e; if (!f) old_game(e);
            e.reg(true, 16, IO + 0x500, 0); e.run(3 * STEP); while (e.cyc % STEP != 85 * k) e.clk();
            E = &e; slot = 700; gap = 0; t_next = e.cyc; acc.clear(); watch = true; cap_off = e.cap.size(); cap_in = 0;
            block(false); if (watch) cap_in = e.cap.size() - cap_off;
            if (!f) wr += cap_in;
            size_t c0 = cap_off + cap_in; e.out.clear(); e.run(3 * STEP);
            for (u32 a = 0x400; a < 0x520; a += 4) g[f].push_back(e.reg(false, 32, IO + a, 0));
            e.run(120 * STEP); o[f] = e.out; c[f].assign(e.cap.begin() + c0, e.cap.end());
        }
        n2++; if (g[0] != g[1]) d_reg++; if (o[0] != o[1]) d_out++; if (c[0] != c[1]) d_cap++; caps += c[1].size(); for (u32 v : o[1]) nz += v != 0;
    }
    snprintf(t, sizeof t, "running states: registers differ in %u, outputs in %u, captures in %u of %u", d_reg, d_out, d_cap, n2); chk(!d_reg && !d_out && !d_cap && caps && nz, t);
    snprintf(t, sizeof t, "%u words captured inside the block", wr); chk(!wr, t);
    printf("running: %u states against an engine out of reset: registers differ in %u, outputs in %u, captures in %u (%u steps with sound, %u words captured); %u words captured inside the block\n", n2, d_reg, d_out, d_cap, nz, caps, wr);
    puts(bad ? "SND_LOAD FAIL" : "SND_LOAD PASS"); return bad != 0;
}
