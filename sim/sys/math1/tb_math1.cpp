// math1_pair: random divisions and roots, restarts, resets and reads at any clock. [--clocks N] [--seed S]
#include "Vmath1_pair.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
static uint64_t s = 1;
static uint64_t rnd() { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s * 0x2545F4914F6CDD1Dull; }
static uint64_t below(uint64_t n) { return (rnd() >> 11) % n; }
static int64_t val() {                          // a value of a random length, or a corner
    switch (below(8)) {
    case 0: { static const int64_t c[] = {0, 1, -1, 2, -2, INT64_MIN, INT64_MAX, INT32_MIN, INT32_MAX, 0xFFFFFFFFll, 0x80000000ll, 0x100000000ll, -0x100000000ll, 3, -3}; return c[below(15)]; }
    case 1: return (int64_t)(1ull << below(64)) * (below(2) ? 1 : -1);
    default: { int n = below(64); int64_t v = (int64_t)(rnd() >> (63 - n) >> 1); return below(2) ? v : -v; } }
}
int main(int argc, char** argv) {
    uint64_t clocks = 3000000; for (int i = 1; i + 1 < argc; i++) { if (!strcmp(argv[i], "--clocks")) clocks = strtoull(argv[i + 1], 0, 0); if (!strcmp(argv[i], "--seed")) s = strtoull(argv[i + 1], 0, 0) * 0x9E3779B97F4A7C15ull | 1; }
    Verilated::commandArgs(argc, argv);
    auto* t = new Vmath1_pair; uint64_t bad = 0, divs = 0, roots = 0, ones = 0, onerd = 0, res = 0, restarts = 0, resets = 0;
    int hold = 0, wait = 0, left = 0, burst = 0; bool was = false, pd = true, pb = false, ps = false; uint32_t q[8]; int qa[8], qn = 0, qi = 0; uint32_t mode = 0;
    t->rst = 1; t->clk = 0; t->we = 0; t->re = 0; t->be = 15; t->wa = 0; t->ra = 0; t->wdata = 0;
    for (int i = 0; i < 4; i++) { t->clk = 0; t->eval(); t->clk = 1; t->eval(); }
    for (uint64_t c = 0; c < clocks && bad < 20; c++) {
        t->ph = c & 1; t->clk = 0; t->rst = below(20000) == 0; resets += t->rst;
        t->we = 0; t->re = 0; t->ra = below(16);
        if (hold) hold--;                       // (the fabric keeps a write's data for the clock after it)
        else if (qi < qn && below(3)) {         // the next write of a set
            t->we = 1; t->wa = qa[qi]; t->wdata = q[qi]; t->be = 15; qi++; hold = 1;
            if ((qa[qi - 1] == 0 || qa[qi - 1] == 12) && below(2)) t->be = 3;
            if (below(40) == 0) t->be = 1 + below(15);
        } else if (qi >= qn && burst) {         // operands written on and on while a root runs
            if (below(3)) { burst--; t->we = 1; t->wa = 4 + below(4); t->wdata = (uint32_t)rnd() >> below(32); t->be = 15; hold = 1 + (below(4) == 0) + 2 * (below(6) == 0); }
        } else if (qi >= qn && wait-- <= 0) {   // a new set: a division, a root, or both
            qn = qi = 0;
            if (below(3)) {
                int64_t d = val(), n = val(); int m = below(9) ? below(3) : 3;
                if (m != 2) d = (int32_t)d;
                if (m == 0) n = (int32_t)n;
                if (below(3) == 0) { __int128 p = (__int128)(int64_t)(rnd() >> (32 + below(31))) * d; n = m == 0 ? (int32_t)p : (int64_t)p; if (below(3) == 0) n += below(3) - 1; }  // multiples, and next to them
                bool md = below(3) == 0 || (int)mode != m; mode = m; int k = 0; uint32_t w[5]; int a[5];
                if (md) { a[k] = 0; w[k++] = m | (rnd() & 0xFFFFFFFC); }
                if (below(4)) { a[k] = 4; w[k++] = (uint32_t)n; } if (below(4)) { a[k] = 5; w[k++] = (uint32_t)(n >> 32); }
                if (below(4)) { a[k] = 6; w[k++] = (uint32_t)d; } if (below(4)) { a[k] = 7; w[k++] = m == 2 || below(2) ? (uint32_t)(d >> 32) : (uint32_t)rnd(); }
                while (k) { int j = below(k); qa[qn] = a[j]; q[qn++] = w[j]; a[j] = a[k - 1]; w[j] = w[--k]; }
            }
            if (below(3) == 0) { uint64_t p = val(); if (below(3) == 0) { qa[qn] = 12; q[qn++] = rnd(); } qa[qn] = 14; q[qn++] = (uint32_t)p; if (below(2)) { qa[qn] = 15; q[qn++] = (uint32_t)(p >> 32); } if (below(6) == 0) burst = 2 + below(16); }
            switch (below(4)) { case 0: wait = below(12); break; case 1: wait = 28 + below(10); break; case 2: wait = 58 + below(14); break; default: wait = below(90); }
        }
        if (!t->we && below(5)) { t->re = 1; static const int k[] = {8, 9, 10, 11, 13}; t->ra = k[below(5)]; }
        t->eval();
        if (t->o_rd != t->n_rd) { if (bad++ < 5) printf("clock %llu: control word %d: %08x, %08x\n", (unsigned long long)c, t->ra, t->o_rd, t->n_rd); }
        if (was) { res++; if (t->o_res != t->n_res) { if (bad++ < 5) printf("clock %llu: result: %08x, %08x\n", (unsigned long long)c, t->o_res, t->n_res); } }
        else if (t->n_res && c > 1) { if (bad++ < 5) printf("clock %llu: %08x with no result read\n", (unsigned long long)c, t->n_res); }
        if (t->n_fix) { ones += t->n_one; onerd += t->n_one && t->re; }
        was = t->re;
        if (pb && !t->o_busy) divs++; if (ps && !t->o_sbusy) roots++;
        if (pb && t->we && (t->wa == 0 || (t->wa >> 2) == 1)) restarts++;
        pb = t->o_busy; ps = t->o_sbusy;
        t->clk = 1; t->eval();
    }
    printf("%s: %llu clocks, %llu differing; %llu divisions (%llu with the remainder |D|, read at once %llu), %llu roots, %llu restarts, %llu resets, %llu results read\n", bad ? "DIFFER" : "EQUIVALENT",
           (unsigned long long)clocks, (unsigned long long)bad, (unsigned long long)divs, (unsigned long long)ones, (unsigned long long)onerd, (unsigned long long)roots, (unsigned long long)restarts, (unsigned long long)resets, (unsigned long long)res);
    return bad != 0;
}
