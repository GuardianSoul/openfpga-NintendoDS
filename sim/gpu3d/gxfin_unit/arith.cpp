// gpu3d_gxfin's arithmetic against the DS's (melonDS's) formulas as gpu3d_gxfu computes them, for every vertex a drawn polygon can hold:
// 0 <= W < 2^24, |X|, |Y|, |Z| <= W. One product per coordinate a * b with a = coordinate + W (one pre-adder, always a sum),
// three 25-bit non-restoring rows a clock.   arith [CASES [SEED [BUG]]]: random; arith all: every coordinate of small W and of W around
// the halving's border and 2^24's end. Planted bugs: 1 X's top bit kept, 2 Z a step short, 3 Z's first sign from its product, 4 Y's
// product not doubled, 5 Z's later product bits lost, 6 (VTXZ) u / 2^15 rounded down
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <initializer_list>
typedef uint32_t u32; typedef int32_t s32; typedef int64_t s64; typedef uint64_t u64;
struct R { u32 fx, fy, fz; };
static bool VZ = false;                                                        // VTXZ: z as the DS makes it
static R oldu(s32 X, s32 Y, s32 Z, u32 W, u32 vp0, u32 vp3, u32 vp4, u32 vp5) {
    R r; W &= 0xFFFFFF;
    if (!W) { r.fx = r.fy = 0; r.fz = 0x7FFE00; return r; }
    u32 px = (u32)X + W, py = W - (u32)Y, den = W; bool big = W > 0xFFFF;
    if (big) { px >>= 1; py >>= 1; den >>= 1; }
    den <<= 1;
    r.fx = ((u32)(px * vp4) / den + vp0) & 0x1FF;
    r.fy = ((u32)(py * vp5) / den + vp3) & 0xFF;
    bool n = Z < 0; u64 az = n ? (u32)-Z : (u32)Z;
    u32 q = (u32)((az << 14) / W);
    u32 z = ((q ^ (n ? 0x7FFFFF : 0)) + (n ? 0x4000 : 0x3FFF)) & 0x7FFFFF;
    r.fz = (z >> 22) & 1 ? 0 : (z >> 15) & 0x7F ? 0xFFFFFF : (z & 0x7FFF) << 9;
    if (VZ) { s64 u = (s64)((az << 17) / W); r.fz = (u32)((((n ? -u : u) + 0x20000) * 0x7FFF) >> 18) << 9; }
    return r;
}
static inline s64 sx(u64 v, int b) { return (s64)(v << (64 - b)) >> (64 - b); }
// the RTL's rows: n steps from the product P (35 bits, signed): the first on P[33:9], then P[8], P[7], ... shifted in; the
// quotient bits in one 15-bit register. sg: the first step's sign (1: the row adds)
static int MUT = 0;
static u32 q15, q19; static s64 rr; static bool ng;
static void steps(s64 P, u32 D, int from, int n, bool first, bool maskx, bool sg, bool wz) {
    for (int k = from; k < from + n; k++) {
        s64 a; bool g;
        if (k == 0 && first) { a = (s64)((u64)(P >> 9) & 0x1FFFFFF); if (maskx) a &= ~(1ll << 24); a = sx((u64)a, 25); g = sg; }
        else { a = sx((u64)(rr << 1 | (k <= 9 ? (P >> (9 - k)) & 1 : 0)), 25); g = ng; }
        // 26-bit row: {a, 1} + {D ^ {25{!g}}, !g}: a - D or a + D, modulo 2^25; its top bit the sign
        u32 t = (u32)((a & 0x1FFFFFF) + (g ? D : (~D & 0x1FFFFFF)) + !g) & 0x1FFFFFF;
        rr = sx(t, 25); ng = (t >> 24) & 1; q19 = (q19 << 1 | (!ng && !wz)) & 0x7FFFF; q15 = q19 & 0x7FFF;
    }
}
static R newu(s32 X, s32 Y, s32 Z, u32 W, u32 vp0, u32 cy, u32 vp4, s32 m5) {
    R r; bool big = (W >> 16) & 0xFF; bool wz = !W; u32 w0 = W & 1;
    u32 D = big ? W & ~1u : W;
    s64 az = W & ~1u; q15 = q19 = 0;
    // X, clocks 4-6: a = X + W; W > FFFFh: its low bit cleared, as both operands' low bits X0 & W0
    u32 x0 = X & 1, l = x0 & w0;
    s64 a = sx((u32)X & 0x1FFFFFE, 25) + az + (big ? 2 * l : x0 + w0);
    s64 P = a * (s64)vp4;
    steps(P, D, 0, 9, true, MUT != 1, (P >> 34) & 1, wz);
    r.fx = wz ? 0 : (q15 + vp0) & 0x1FF;
    // Y, clocks 7-9 (eight steps): a = Y + W, the product negated and doubled (-2 Viewport[5]); W > FFFFh: both low bits Y0 & !W0
    u32 y0 = Y & 1; l = y0 & !w0;
    a = sx((u32)Y & 0x1FFFFFE, 25) + az + (big ? 2 * l : y0 + w0);
    P = a * (s64)(MUT == 4 ? m5 : 2 * m5);
    steps(P, D, 0, 8, true, false, (P >> 34) & 1, wz);
    // Z, clocks 9 (the third row) to 14 (sixteen steps): a = Z + W, times 256 or -256
    bool zn = Z < 0;
    s64 PZ = (sx((u32)Z & 0x1FFFFFF, 25) + (s64)W) * (zn ? -256 : 256);
    steps(PZ, W, 0, 1, true, false, MUT == 3 ? (PZ >> 34) & 1 : zn, wz);
    // clock 10: FY = q[8:1] + vp3 + vp5 (q[0] is Z's first)
    u32 s = (q15 + ((cy & 255) << 1)) & 0x7FFF; if (wz) s = 0;
    r.fy = (s >> 1) & 0xFF;
    steps(MUT == 5 ? 0 : PZ, W, 1, MUT == 2 ? 14 : 15, false, false, false, wz);
    u32 z = (zn ? ~q15 : q15 + 0x7FFF) & 0x7FFF;
    if (wz) z &= 0x3FFF;
    if (VZ) {                                                                  // three steps more, then u less u / 2^15 rounded up, / 8
        steps(MUT == 5 ? 0 : PZ, W, 16, 3, false, false, false, wz);
        s32 k = zn ? (s32)(q19 >> 15 & 7) - 7 : -(s32)((q19 >> 15) + ((q19 & 0x7FFF) != 0 && MUT != 6));
        z = wz ? 0x3FFF : ((((q19 & 0x3FFFF) ^ (zn ? 0x3FFFF : 0)) + (u32)k) & 0x3FFFF) >> 3;
    }
    r.fz = z << 9;
    return r;
}
static u64 s = 88172645463325252ull;
static inline u64 rnd() { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s; }
static s32 coord(u32 W) {
    u64 k = rnd();
    switch (k & 15) {
        case 0: return W; case 1: return -(s32)W; case 2: return 0; case 3: return W ? (s32)W - 1 : 0; case 4: return W ? 1 - (s32)W : 0;
        case 5: { u32 e = (k >> 8) % 40; return e <= W ? (s32)(W - e) : 0; }
        case 6: { u32 e = (k >> 8) % 40; return e <= W ? -(s32)(W - e) : 0; }
        case 7: { s32 e = (s32)((k >> 8) % 65) - 32; return (u32)abs(e) <= W ? e : 0; }
        case 8: { s32 h = W / 2 + (s32)((k >> 8) % 9) - 4; return h >= 0 && (u32)h <= W ? h : 0; }
        default: return (s32)((s64)((k >> 8) % (2ull * W + 1)) - (s64)W);
    }
}
// every (coordinate, W) of small W and of W around the halving's border and 2^24's end, each with several viewports
static int all() {
    u64 n = 0, bad = 0;
    auto one = [&](s32 X, s32 Y, s32 Z, u32 W, u32 vp0, u32 vp3, u32 vp4, u32 vp5) {
        R a = oldu(X, Y, Z, W, vp0, vp3, vp4, vp5), b = newu(X, Y, Z, W, vp0, (vp3 + vp5) & 255, vp4, -(s32)vp5); n++;
        if (a.fx != b.fx || a.fy != b.fy || a.fz != b.fz) if (bad++ < 5) printf("X %d Y %d Z %d W %u: old %u %u %06x new %u %u %06x\n", X, Y, Z, W, a.fx, a.fy, a.fz, b.fx, b.fy, b.fz);
    };
    static const u32 V[][4] = {{0, 0, 256, 192}, {16, 32, 192, 128}, {0, 0, 256, 0}, {7, 9, 255, 191}, {200, 100, 1, 1}, {0, 0, 511, 255}, {3, 250, 300, 77}, {128, 0, 128, 96}};
    for (u32 W = 0; W <= 3000; W++) for (s32 x = -(s32)W; x <= (s32)W; x++) for (auto& v : V) one(x, x, x, W, v[0], v[1], v[2], v[3]);
    for (u32 b : {0xFFF0u, 0xFFFF00u, 0x7FFFF0u, 0x1FFF0u}) for (u32 W = b; W < b + 256 && W < 0x1000000; W += b == 0xFFF0u || b == 0x1FFF0u ? 1 : 15) {
        u32 st = W > 200000 ? W / 20011 : 7;
        for (s64 x = -(s64)W; x <= (s64)W; x += st) one((s32)x, (s32)x, (s32)x, W, 0, 0, 256, 192);
        for (s32 e = 0; e < 300; e++) for (auto& v : V) { one(W - e, W - e, W - e, W, v[0], v[1], v[2], v[3]); one(e - (s32)W, e - (s32)W, e - (s32)W, W, v[0], v[1], v[2], v[3]); one(e - 150, e - 150, e - 150, W, v[0], v[1], v[2], v[3]); }
    }
    printf("%llu cases, %llu wrong\n", (unsigned long long)n, (unsigned long long)bad); return bad != 0;
}
// X = W + 1 and Y = -W - 1: a clipped vertex one step outside (gpu3d_gxclip1 CLXY: its X or Y and its W are rounded each on its own)
static int edge() {
    static const u32 V[][4] = {{0, 0, 256, 192}, {16, 32, 192, 128}, {0, 0, 256, 0}, {7, 9, 255, 191}, {200, 100, 1, 1}, {0, 0, 511, 255}, {3, 250, 300, 77}, {128, 0, 128, 96}};
    u64 n = 0, bx = 0, by = 0; u32 wx = 0, wy = 0;
    for (u32 W = 1; W < 0xFFFFFF; W += W < 300000 ? 1 : 97) for (auto& v : V) {
        R a = oldu((s32)W + 1, -(s32)W - 1, 0, W, v[0], v[1], v[2], v[3]), b = newu((s32)W + 1, -(s32)W - 1, 0, W, v[0], (v[1] + v[3]) & 255, v[2], -(s32)v[3]); n++;
        if (a.fx != b.fx) { bx++; wx = W; } if (a.fy != b.fy) { if (by++ < 5) printf("Y = -W - 1, W %u, height %u: DS %u, unit %u\n", W, v[3], a.fy, b.fy); wy = W; }
    }
    printf("edge: %llu cases, X = W + 1 wrong in %llu (largest W %u), Y = -W - 1 wrong in %llu (largest W %u)\n", (unsigned long long)n, (unsigned long long)bx, wx, (unsigned long long)by, wy); return bx || by;
}
int main(int c, char** v) {
    VZ = getenv("VTXZ") != nullptr;
    if (c > 1 && !strcmp(v[1], "all")) return all();
    if (c > 1 && !strcmp(v[1], "edge")) return edge();
    u64 n = c > 1 ? strtoull(v[1], 0, 0) : 100000000ull; if (c > 3) MUT = atoi(v[3]); if (c > 2) s ^= strtoull(v[2], 0, 0) * 0x9E3779B97F4A7C15ull;
    u64 bad = 0, badx = 0, bady = 0, badz = 0;
    for (u64 i = 0; i < n; i++) {
        u64 k = rnd(); u32 W;
        int sh = k % 25; W = (u32)((k >> 8) & 0xFFFFFF) >> (24 - (sh > 24 ? 24 : sh));
        if (((k >> 40) & 31) == 0) W = 1u << ((k >> 48) % 24);
        if (((k >> 40) & 31) == 1) W = (1u << ((k >> 48) % 25)) - 1;
        if (((k >> 40) & 31) == 2) W = 0xFFFF + ((k >> 48) % 5);
        s32 X = coord(W), Y = coord(W), Z = coord(W);
        k = rnd();
        u32 x0 = k & 255, y0 = (k >> 8) & 255, x1 = (k >> 16) & 255, y1 = (k >> 24) & 255;
        switch ((k >> 40) & 7) { case 0: case 1: case 2: x0 = 0; y0 = 0; x1 = 255; y1 = 191; break; case 3: if (x1 < x0) { u32 t = x0; x0 = x1; x1 = t; } if (y1 < y0) { u32 t = y0; y0 = y1; y1 = t; } break; default: break; }
        u32 v0 = x0, v1 = (191 - y0) & 255, v2 = x1, v3 = (191 - y1) & 255, v4 = (v2 - v0 + 1) & 511, v5 = (v1 - v3 + 1) & 255;
        R a = oldu(X, Y, Z, W, v0, v3, v4, v5), b = newu(X, Y, Z, W, v0, (v3 + v5) & 255, v4, -(s32)v5);
        if (a.fx != b.fx || a.fy != b.fy || a.fz != b.fz) {
            badx += a.fx != b.fx; bady += a.fy != b.fy; badz += a.fz != b.fz;
            if (bad++ < 10) printf("X %d Y %d Z %d W %u vp %u %u %u %u: old %u %u %06x new %u %u %06x\n", X, Y, Z, W, v0, v3, v4, v5, a.fx, a.fy, a.fz, b.fx, b.fy, b.fz);
        }
    }
    printf("%llu cases, %llu wrong (x %llu y %llu z %llu)\n", (unsigned long long)n, (unsigned long long)bad, (unsigned long long)badx, (unsigned long long)bady, (unsigned long long)badz);
    return bad != 0;
}
