// g3dreplay TRACE SVC LAT N M : replays a frame's texture and palette requests (F / W flush / T|P addr clock: the raster's own time, its
// stalls taken out) through the cache RTL. The front runs at most N texel requests ahead of the texel stage and that one M palette requests ahead
// of the palette stage; one block port for both caches (a block every SVC clocks, its 2 beats LAT clocks later, 4 on the way). Every answer is
// checked. Prints the clocks the frame loses to texels (at its end, and at 60 % and 80 % of its requests) and the blocks read.
#include "Vg3dreplay_top.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <vector>
#include <deque>
#include <algorithm>
struct R { uint32_t a; long e; }; static uint64_t word(int c, uint32_t w) { uint64_t x = (w + 1 + c * 0x9000000ull) * 0x9E3779B97F4A7C15ull; return x ^ x >> 29; }
int main(int ac, char** av) {
    FILE* f = fopen(av[1], "r"); int SVC = atoi(av[2]), LAT = atoi(av[3]), D[2] = {atoi(av[4]), atoi(av[5])}; std::vector<R> q[2]; std::vector<std::vector<R>> fr[2]; char l[64]; bool any = false;
    std::vector<std::vector<R>> F0, F1;
    while (fgets(l, 64, f)) { if (l[0] == 'F') { if (any) { F0.push_back(q[0]); F1.push_back(q[1]); } q[0].clear(); q[1].clear(); any = true; } else if (l[0] != 'W') { R r; sscanf(l + 2, "%x %ld", &r.a, &r.e); q[l[0] == 'P'].push_back(r); } }
    F0.push_back(q[0]); F1.push_back(q[1]);
    auto* t = new Vg3dreplay_top; long now = 0, bad = 0; auto edge = [&] { t->clk = 0; t->clk2 = 0; t->eval(); Verilated::timeInc(1); t->clk2 = 1; t->eval(); Verilated::timeInc(1); t->clk2 = 0; t->eval(); Verilated::timeInc(1); t->clk = 1; t->clk2 = 1; t->eval(); Verilated::timeInc(1); now++; };
    t->rst = 1; t->flush = 0; t->t_req = t->p_req = 0; t->b_ack = 0; t->b_rvalid = 0; for (int i = 0; i < 2000; i++) edge(); t->rst = 0; for (int i = 0; i < 3000; i++) edge();
    for (size_t n = 0; n < F0.size(); n++) { t->flush = 1; edge(); t->flush = 0; for (int i = 0; i < 3000; i++) edge();
        std::vector<R>* s[2] = {&F0[n], &F1[n]}; long t0 = now - std::min(s[0]->front().e, s[1]->empty() ? 1L << 60 : s[1]->front().e) + 50; size_t is[2] = {0, 0}, an[2] = {0, 0}, us[2] = {0, 0}; long sh[3] = {0, 0, 0}, at60 = 0, at80 = 0, blk[2] = {0, 0}, busf = 0; const long SLH = 9;
        std::deque<long> ans[2]; std::vector<long> iss[2] = {std::vector<long>(s[0]->size()), std::vector<long>(s[1]->size())}; struct B { long at; int c; uint32_t w; int k; }; std::deque<B> pend; int prio = 0; std::vector<long> ut[2] = {std::vector<long>(s[0]->size()), std::vector<long>(s[1]->size())};
        while (us[0] < s[0]->size() || us[1] < s[1]->size()) { long c = now - t0;
            // the stages take their answers in order, one a clock at most, not before their own time
            for (int k = 0; k < 2; k++) if (us[k] < an[k]) { long w = iss[k][us[k]] + SLH; if (c >= w) { ut[k][us[k]] = c; long d = c - (*s[k])[us[k]].e - SLH; sh[k + 1] = std::max(0L, d); us[k]++; } }
            size_t p = us[0]; if (!at60 && p >= s[0]->size() * 6 / 10) at60 = sh[1] + 1; if (!at80 && p >= s[0]->size() * 8 / 10) at80 = sh[1] + 1;
            for (int k = 0; k < 2; k++) { bool go = is[k] < s[k]->size() && (*s[k])[is[k]].e + sh[k] <= c && is[k] - us[k] < (size_t)D[k]; if (is[k] < s[k]->size() && k == 0 && !go && (*s[k])[is[k]].e + sh[0] <= c) sh[0] = c + 1 - (*s[k])[is[k]].e;
                uint32_t a = go ? (*s[k])[is[k]].a : 0; if (k) { t->p_req = go; t->p_addr = a; } else { t->t_req = go; t->t_addr = a; } if (go) { iss[k][is[k]] = c; is[k]++; } }
            // the block port
            t->b_ack = 0; if (busf <= c && pend.size() < 4) { int r = t->b_req; int k = (r & 1) ? 0 : (r & 2) ? 1 : -1; if (k >= 0) { t->b_ack = 1 << k; uint32_t w = k ? (t->b_blk1 * 4u + t->b_word1) : (t->b_blk0 * 4u + t->b_word0); long at = std::max(c + LAT, pend.empty() ? 0L : pend.back().at + 2); pend.push_back({at, k, w, 0}); busf = c + SVC; blk[k]++; } }
            t->b_rvalid = 0; if (!pend.empty() && pend.front().at <= c) { B& b = pend.front(); t->b_rvalid = 1 << b.c; t->b_rdata = word(b.c, b.w + b.k); if (++b.k == 2) pend.pop_front(); }
            edge();
            for (int k = 0; k < 2; k++) if (k ? t->p_valid : t->t_valid) { uint32_t a = (*s[k])[an[k]].a; uint16_t w = word(k, a >> 3) >> (16 * (a >> 1 & 3)), g = k ? t->p_data : t->t_data; if (w != g && bad++ < 5) printf("WRONG cache %d answer %zu\n", k, an[k]); an[k]++; }
            if (now - t0 > 20000000) { printf("HANG\n"); return 1; } }
        printf("frame %zu: %zu + %zu requests; lost %.1fK clk (at 60 %% %.1fK, 80 %% %.1fK); blocks %.1fK + %.1fK; %ld wrong\n", n, s[0]->size(), s[1]->size(), std::max({sh[0], sh[1], sh[2]}) / 1e3, at60 / 1e3, at80 / 1e3, blk[0] / 1e3, blk[1] / 1e3, bad); }
    return bad != 0; }
