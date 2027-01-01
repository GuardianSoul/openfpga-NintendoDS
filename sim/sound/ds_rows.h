// The DS's sound rows again on the engine (tb_sound.cpp --ds-rows ipcsnd_snd.csv, --ds-stop dsunits_a7.csv): the register programs of
// sw/hwref/ipcsnd (arm7.c sound(), chan(); main.c sample(), play()) and sw/hwref/dsunits (arm7.c chan(), touch(), sound(): the step
// "sstop"), with the engine's steps running freely, one every 1,024 clocks, and a poll of the ARM7's every 46 clocks as on the DS.
#pragma once
#include <fstream>
#include <sstream>
struct DsProbe
{
    Mem mem; Rtl r;
    DsProbe() { r.fetch = [&](u32 a) { return mem.rd(a); }; r.capw = [&](u32 a, u32 v) { mem.wr(a, v); }; }
    void go() { r.live = true; }
    void w32(u32 a, u32 v) { r.reg(true, 32, a, v); run(8); }
    void w16(u32 a, u32 v) { r.reg(true, 16, a, v); run(8); }
    void w8(u32 a, u32 v) { r.reg(true, 8, a, v); run(8); }
    u32 rd(int bits, u32 a) { u32 v = r.reg(false, bits, a, 0); run(8); return v; }
    void run(u32 n) { while (n--) r.clock(); }
    s16 half(u32 a) { return (s16)(mem.rd(a & ~3u) >> ((a & 2) * 8)); }
    void put16(u32 a, u16 v) { u32 w = mem.rd(a & ~3u); w = a & 2 ? (w & 0xFFFF) | (u32)v << 16 : (w & 0xFFFF0000) | v; mem.wr(a & ~3u, w); }
};
static std::vector<std::vector<std::string>> ds_csv(const std::string& f)
{
    std::vector<std::vector<std::string>> o; std::ifstream in(f); std::string l, x;
    while (std::getline(in, l)) { if (l.empty() || l[0] == '#') continue; std::vector<std::string> c; std::stringstream s(l); while (std::getline(s, x, ',')) c.push_back(x); o.push_back(c); }
    return o;
}
// part,fmt,on,loop,pnt,len,timer,hold,mixer,rep,ok,busy_end,t_busy,gap,mark,mark_bad,cut,runs
static int run_ds_rows(const std::string& f)
{
    const u32 SMP = 0x02010000, ZERO = 0x02011000, MRK = 0x02011010, CAP0 = 0x02012000, CAP1 = 0x02013000, N = 512;
    int rows = 0, bad = 0, moved = 0; std::map<std::string, int> kinds;
    for (auto& c : ds_csv(f))
    {
        if (c.size() < 18 || c[0] == "part") continue;
        auto n = [&](int i) { return (u32)strtol(c[i].c_str(), nullptr, 10); };
        const u32 fmt = c[1] == "pcm8" ? 0 : c[1] == "pcm16" ? 1 : 2, on = n(2), loop = n(3), pnt = n(4), len = n(5), timer = n(6), hold = n(7), mixer = n(8);
        DsProbe p;
        for (u32 i = 0; i < 48; i++)          // GUARD 8 words, 8 words, 8 words
        {
            int k = (int)i - 16, k8 = (int)i * 2 - 32;
            auto b = [&](int j) -> u32 { return fmt == 2 ? 0 : j >= 0 && j < 32 ? 8 + j * 3 : (0x80 + j + 32) & 0xFF; };
            u16 h = fmt == 1 ? (k >= 0 && k < 16 ? 0x0800 + k * 0x0611 : 0x8100 + i * 0x0123) : b(k8) | b(k8 + 1) << 8;
            if (fmt == 2 && i == 17) h = 60;
            p.put16(SMP + 2 * i, h);
        }
        for (int i = 0; i < 4; i++) { p.mem.wr(ZERO + 4 * i, 0); p.mem.wr(MRK + 4 * i, 0x40004000); }
        const u32 L = 1u << 27 | 1u << 29 | 1u << 31;
        auto chan = [&](int ch, u32 src, u32 t, u32 pn, u32 ln, u32 cnt) {
            p.w32(CH(ch, 4), src); p.w16(CH(ch, 8), (u16)-t); p.w16(CH(ch, 10), pn); p.w32(CH(ch, 12), ln); p.w32(CH(ch, 0), cnt); };
        p.go(); p.run(37 * (rows + 1) % 1024);
        p.w16(SND + 0x108, 0);
        for (int i = 0; i < 16; i++) p.w32(CH(i, 0), 0);
        p.w16(SND + 0x100, 0x807F); p.run(3000);
        chan(1, ZERO, 512, 0, 4, L); chan(3, ZERO, 512, 0, 4, L); chan(2, MRK, 512, 0, 4, L | 127u << 16 | 127);
        chan(0, SMP + 32, timer, pnt, len, 0);
        p.run(8192);
        p.w32(SND + 0x110, CAP0); p.w16(SND + 0x114, N / 2); p.w32(SND + 0x118, CAP1); p.w16(SND + 0x11C, N / 2);
        while (p.r.cyc % STEP_CLOCKS != 600) p.run(1);      // (between two steps; below: past channel 0's turn in the next)
        p.w16(SND + 0x108, 0x8600 | 0x84 | (mixer ? 0 : 2));
        // The DS starts the capture, then the channel, each on its own timer; the engine takes both at its next step. A step between the
        // two writes keeps their order (without it the capture is one sample early: the grid, not the rules asked here)
        while (p.r.cyc % STEP_CLOCKS != 40) p.run(1);
        const u64 t0 = p.r.cyc; long busy = -1;
        if (on) p.w32(CH(0, 0), 1u << 31 | fmt << 29 | (loop ? 1u : 2u) << 27 | (hold ? 1u << 15 : 0) | 127);
        for (;;)
        {
            u64 t = p.r.cyc;
            if (busy < 0 && on && !(p.rd(8, CH(0, 3)) & 0x80)) { p.w8(CH(2, 0), 64); busy = (long)(t - t0); }
            if (!(p.rd(16, SND + 0x108) & 0x8080) || t - t0 > 2 * N * 1024) break;
            p.run(10);
        }
        const bool ok = !(p.rd(16, SND + 0x108) & 0x8080);
        const u32 end = p.rd(32, CH(0, 0)) >> 31;
        p.run(4000);
        // play(): runs of equal samples, and where the marker's level halves
        std::vector<std::pair<int, int>> rn; u32 mk = N, mkbad = 0; bool cut = false;
        for (u32 i = 0; i < N; i++)
        {
            int v = p.half(CAP0 + 2 * i), k = p.half(CAP1 + 2 * i);
            if (rn.size() && rn.back().first == v) rn.back().second++;
            else if (rn.size() < 56) rn.push_back({v, 1});
            else cut = true;
            if (k == 0x2000) { if (mk == N) mk = i; } else if (k != 0x4000 || mk != N) mkbad++;
            if (cut && mk < i) break;
        }
        std::string s; for (auto& x : rn) s += (s.empty() ? "" : " ") + std::to_string(x.first) + ":" + std::to_string(x.second);
        // the DS's row: the same levels in the same order and for the same time, the busy bit's end within a poll, the marker's step
        const long db = strtol(c[12].c_str(), nullptr, 10);
        const bool same = s == c[17], t_ok = (db < 0) == (busy < 0) && (db < 0 || std::labs(db - busy) <= 1024 + 118);
        const bool m_ok = std::labs((long)mk - (long)n(14)) <= 1;
        if (mk != n(14)) moved++;
        rows++;
        const std::string kind = c[0] + (c[0] == "loop" ? (pnt + len < 4 && on ? " under 4 words" : "") : pnt + len < 4 ? " under 4 words" : hold == 1 ? " hold" : "");
        if (!ok || !same || !t_ok || !m_ok || mkbad || end != n(11) || cut != (n(16) == 1))
        {
            bad++; kinds[kind]++;
            if (kinds[kind] <= 2) printf("  %s %s %u+%u T%u hold %u mixer %u: busy off %ld, mark %u, end %u, %.60s ... %s\n      the DS: busy off %ld, mark %u, end %u, %.60s ... %s\n",
                c[0].c_str(), c[1].c_str(), pnt, len, timer, hold, mixer, busy, mk, end, s.c_str(), s.size() > 40 ? s.c_str() + s.size() - 40 : "", db, n(14), n(11), c[17].c_str(), c[17].size() > 40 ? c[17].c_str() + c[17].size() - 40 : "");
        }
    }
    printf("%s ds-rows: %d of %d rows as the DS's; the marker's step one sample away in %d", bad ? "FAIL" : "PASS", rows - bad, rows, moved);
    for (auto& k : kinds) printf("; %d of '%s' differ", k.second, k.first.c_str());
    printf("\n");
    return bad || !rows;
}
// case,index,value: sstop_u{0,1}_{mix,ch}_NAME,{capture,mixer},VALUE
static int run_ds_stop(const std::string& f)
{
    static const char* const m[] = { "stop_hold", "stop", "stop_then_hold", "held_then_clear", "held_then_vol64", "stop_hold_then_clear", "playing" };
    std::map<std::string, int> want; int rows = 0, bad = 0;
    for (auto& c : ds_csv(f)) if (c.size() == 3 && c[0].rfind("sstop_u", 0) == 0) want[c[0] + "," + c[1]] = atoi(c[2].c_str());
    const u32 LEV = 0x02010000, Z = 0x02010100, BUF = 0x02012000, H = 1u << 15, E = 1u << 31;
    for (u32 u = 0; u < 2; u++) for (u32 ch = 0; ch < 2; ch++) for (int k = 0; k < 7; k++)
    {
        const int mode = 4 + k; const u32 a = u * 2, b = a + 1, x = b ^ 2, w = u ^ 1;
        DsProbe p;
        for (int i = 0; i < 8; i++) { p.mem.wr(LEV + 4 * i, 0x20002000); p.mem.wr(Z + 4 * i, 0); }
        for (u32 i = 0; i < 0x200; i += 4) p.mem.wr(BUF + i, 0x5A5A5A5A);
        auto chan = [&](u32 c, u32 src, u32 vol, u32 rep, bool hold) {
            p.w32(CH(c, 0), 0); p.w32(CH(c, 4), src); p.w16(CH(c, 8), (u16)-512); p.w16(CH(c, 10), 0); p.w32(CH(c, 12), 8);
            p.w32(CH(c, 0), vol | (hold ? H : 0) | 64u << 16 | rep << 27 | 1u << 29 | E); };
        p.go(); p.run(91 * (rows + 1) % 1024);
        p.w16(SND + 0x108, 0); p.w16(SND + 0x100, 0x807F);
        for (int i = 0; i < 16; i++) p.w32(CH(i, 0), 0);
        chan(a, LEV, 127, mode == 7 || mode == 8 ? 2 : 1, mode == 7 || mode == 8); chan(b, Z, 0, 1, false); chan(x, Z, 0, 1, false);
        p.run(80000);
        u32 v = p.rd(32, CH(a, 0));
        if (mode == 4 || mode == 9) p.w32(CH(a, 0), (v & ~E) | H);
        if (mode == 5 || mode == 6) p.w32(CH(a, 0), v & ~(E | H));
        if (mode == 7) p.w32(CH(a, 0), v & ~H);
        if (mode == 8) p.w32(CH(a, 0), (v & ~127u) | 64);
        p.run(80000);
        if (mode == 6) p.w32(CH(a, 0), p.rd(32, CH(a, 0)) | H);
        if (mode == 9) p.w32(CH(a, 0), p.rd(32, CH(a, 0)) & ~H);
        if (mode == 6 || mode == 9) p.run(80000);
        for (u32 i : {u, w}) { p.w32(SND + 0x110 + 8 * i, BUF + 0x100 * i); p.w16(SND + 0x114 + 8 * i, 32); p.w8(SND + 0x108 + i, 4 | (i == u ? 2 * ch : 0)); }
        p.w16(SND + 0x108, p.rd(16, SND + 0x108) | 0x8080);
        for (int i = 0; i < 4000 && (p.rd(16, SND + 0x108) & 0x8080); i++) p.run(40);
        p.run(4000);
        for (u32 q = 0; q < 2; q++)
        {
            const u32 buf = BUF + 0x100 * (q ? w : u); const int got = p.half(buf + 126); bool flat = true;
            for (int i = 40; i < 64; i++) if (p.half(buf + 2 * i) != got) flat = false;
            const std::string key = "sstop_u" + std::to_string(u) + (ch ? "_ch_" : "_mix_") + m[k] + (q ? ",mixer" : ",capture");
            rows++;
            if (!want.count(key) || want[key] != got || !flat) { if (bad++ < 12) printf("  %s: %d%s, the DS %d\n", key.c_str(), got, flat ? "" : " (not flat)", want.count(key) ? want[key] : -99999); }
        }
    }
    printf("%s ds-stop: %d of %d values as the DS's\n", bad ? "FAIL" : "PASS", rows - bad, rows);
    return bad != 0;
}
