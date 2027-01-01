// The search behind gpu2d_cache HASH 6 (gpu2d_obj OHASH 6): idx = b[7:0] ^ the XOR of a mask for each set bit of {b[14], b[12:8]}.
// objidx N TRACE...: N random mask sets that meet the rules (okh, ok), ranked by the blocks a direct-mapped cache reads on the traces.
// A trace: the OBJ side's block lookups of a bench run, 4 hex digits {engine, 0, b[12:0]} a line, "J<engine> <line>[ C]" at a job's start, C if the
// cache starts over. Made with these lines before gpu2d_obj's endmodule (tb_gpu2d --dump FILE > TRACE):
//   blk_t tr_b; logic tr_v = 0;
//   always_ff @(posedge clk) if (os == O_INIT && !w_on) begin tr_v <= 0; $display("J%0d %0d%s", j_eng, j_line, cclear ? " C" : ""); end
//     else if (p0_v && p0_in && !stall && (!tr_v || t_ablk != tr_b)) begin tr_v <= 1; tr_b <= t_ablk; $display("%x", {t_ablk[14], t_ablk[12:0]}); end
// Chosen: 33 99 60 c0 28 e5c. It is ranked second here; the first reads twice the extra blocks in scenes that get worse at all (o)
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>
#include <string>
#include <algorithm>
#include <random>
using namespace std; typedef unsigned char u8; typedef unsigned short u16;
struct T { string n; vector<int> a; }; vector<T> ts;
static u8 tab[64];
static void mk(const u8* c) { for (int v = 0; v < 64; v++) { u8 x = 0; for (int k = 0; k < 6; k++) if (v >> k & 1) x ^= c[k]; tab[v] = x; } }
static long run(const T& t) { static int tag[256]; memset(tag, -1, sizeof tag); long m = 0;
  for (int v : t.a) { if (v == -1) { memset(tag, -1, sizeof tag); continue; } int hi = (v >> 8 & 31) | (v >> 13 & 1) << 5; u8 i = (v & 255) ^ tab[hi]; if (tag[i] != v) { tag[i] = v; m++; } } return m; }
static bool rank_ok(vector<int> v) { int n = v.size(); for (int s = 1; s < 1 << n; s++) { int x = 0; for (int i = 0; i < n; i++) if (s >> i & 1) x ^= v[i]; if (!x) return false; } return true; }
static int W(int x) { return __builtin_popcount(x); }

static int Q1;                                                            // 256-color columns with a single bit
static bool okh(const u8* h) { Q1 = 0;                                    // h: bits 7:3
  for (int i = 0; i < 6; i++) { if (!(h[i] >> 1)) return false; Q1 += W(h[i] >> 1) < 2; for (int j = 0; j < i; j++) if (h[i]>>1 == h[j]>>1) return false; }
  if (Q1 > 1) return false;
  if (!rank_ok({h[0], h[1], h[2], h[3], h[4]}) || !rank_ok({h[0]&7, h[1]&7, h[2]&7}) || !rank_ok({h[0]>>1&7, h[1]>>1&7, h[2]>>1&7})) return false;
  for (int b = 0; b < 5; b++) { int n = 0; for (int k = 0; k < 6; k++) n += h[k] >> b & 1; if (n > 3) return false; }
  return true; }
static bool ok(const u8* c) {
  if (!rank_ok({c[0]&15, c[1]&15, c[5]&15}) || !(c[0]&7) || !(c[5]&7) || (c[0]&7) == (c[5]&7)) return false;
  for (int b = 0; b < 3; b++) { int n = 0; for (int k = 0; k < 6; k++) n += c[k] >> b & 1; if (n > 3) return false; }
  return true; }
int main(int argc, char** argv) {
  int N = atoi(argv[1]);
  for (int i = 2; i < argc; i++) { FILE* f = fopen(argv[i], "r"); T t; t.n = argv[i]; char l[2000]; while (fgets(l, sizeof l, f)) { if (l[0] == 'J') { if (strchr(l, 'C')) t.a.push_back(-1); } else if (strlen(l) == 5) t.a.push_back(strtol(l, 0, 16)); } fclose(f); if (t.a.size() > 50) ts.push_back(t); }
  auto show = [&](const char* n, const u8* c) { mk(c); printf("%-28s", n); long s = 0; for (auto& t : ts) { long m = run(t); s += m; printf(" %6ld", m); } printf("  sum %ld\n", s); };
  printf("%-28s", ""); for (auto& t : ts) { string s = t.n.substr(t.n.rfind('/') + 1); printf(" %6s", s.substr(0, 6).c_str()); } puts("");
  u8 c0[6] = {1,2,4,8,16,0}, cp[6] = {8|1<<0<<0, 0, 0, 0, 0, 0};
  // PR 11: {b[15:14], b[10:8], b[13:11]}
  cp[0] = 1<<3; cp[1] = 1<<4; cp[2] = 1<<5; cp[3] = 1; cp[4] = 2; cp[5] = 1<<6;
  show("c0^c1 (today)", c0); show("PR 11", cp);
  vector<long> base; mk(c0); for (auto& t : ts) base.push_back(run(t));
  mt19937 r(1);
  vector<u8> hv; for (int x = 0; x < 32; x++) if (W(x) >= 2) hv.push_back(x); vector<u8> lo; for (int x = 0; x < 8; x++) if (W(x) <= 2) lo.push_back(x);
  struct R { long over, sum; int bits; u8 c[6]; double sc; }; vector<R> rs; long tried = 0;
  while ((long)rs.size() < N) { R q{0, 0, 0}; u8 h[6]; do { for (auto& x : h) x = hv[r() % hv.size()]; if (++tried > 2000000000L) { puts("none"); return 1; } } while (!okh(h)); int q1 = Q1;
    do for (int k = 0; k < 6; k++) q.c[k] = h[k] << 3 | (k > 1 && k < 5 && r() % 2 ? 0 : lo[r() % lo.size()]); while (!ok(q.c)); mk(q.c);
    for (int k = 0; k < 6; k++) q.bits += W(q.c[k]);
    for (size_t i = 0; i < ts.size(); i++) { long m = run(ts[i]); q.sum += m; q.over += max(0L, m - base[i]); } q.sc = q.over * 3 + q.sum + 40 * q.bits; rs.push_back(q); }
  sort(rs.begin(), rs.end(), [](const R& a, const R& b) { return a.sc < b.sc; });
  printf("%ld tried, %zu meet the rules\n", tried, rs.size());
  for (int i = 0; i < 16; i++) { char n[80]; auto& c = rs[i].c; sprintf(n, "%02x %02x %02x %02x %02x e%02x b%d o%ld", c[0], c[1], c[2], c[3], c[4], c[5], rs[i].bits, rs[i].over); show(n, c); }
  auto& m = rs[rs.size() / 2]; show("median", m.c);
}
