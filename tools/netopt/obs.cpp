// obs.cpp IN OUT: cell inputs that make no difference where it counts (obs.py writes IN and puts OUT into the netlist; obseq.py proves the result).
//
// The simplification of the passes (mfs.py) looks at the logic up to three cells before a cell and two behind it. This one looks at all of it, up to
// the registers: a cell may take another value wherever no register's next value  ena ? (sclr ? 0 : sload ? asdata : d) : q , no write into a memory, no
// multiplier and no pin can tell. For each cell with two to seven inputs, those behind the logic first: which inputs can go, and which can be replaced by
// one net that is there already? Random patterns throw out most of it, a SAT solver answers for the rest in a window round the cell (what lies outside
// counts as seen). Gains are in ALMs by the placed prices (docs/fitting.md, 2026-12-20: six inputs .9, five .65, fewer .28), with the cells only this
// one read. A change may not make the ends of the paths worse by more than NETOPT_OBS_RISK for each ALM (the estimate of remap.py, which obs.py hands over).
//
// NETOPT_WORKERS processes each take the next cell of a round (ROUND cells) on the netlist as it stands. What they find is put in in the order of the
// list, and looked at again where an earlier change of the round touched the cells the answer rests on. All limits count work, not time, so the result is
// the same for any number of processes.
//
// IN: N out k in.. table plain name | R d ena sclr sload asdata q name (literals: net * 2 + inverted, -1 = 0, -2 = 1; what a write port takes in has its
// write enable as ena and q = -1) | O net seen as it is | F net whose cell stays | M net that can be unknown (xrob.py) | A net when clocks first |
// T net delay k in.. behind a block without a clock | E net limit d | K net latest (and no more readers) | D net latest | Q net wanted | B net readers that are no plain cells | V net no
// new cell may read | Z number of nets; IN.names has their names. OUT: D name | C name k in.. table
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <vector>
#include <string>
#include <algorithm>
#include <queue>
#include <unordered_map>
#include <chrono>
#include <cmath>
#include <sys/wait.h>
#include <sys/mman.h>
#include <atomic>
#include <map>
#include <unistd.h>
#include <poll.h>
using namespace std;
typedef uint64_t u64;
typedef unsigned __int128 u128;
static int W = 64, ST = 64;  // words of patterns in use, words kept
static u64 rs = 0x9E3779B97F4A7C15ull;
static u64 rnd() {
    rs ^= rs << 13;
    rs ^= rs >> 7;
    rs ^= rs << 17;
    return rs * 0x2545F4914F6CDD1Dull;
}
// ---------------------------------------------------------------- truth tables of up to 7 inputs
static u128 VAR[7];
static u128 full(int k) { return k == 7 ? ~(u128)0 : (((u128)1) << (1 << k)) - 1; }
static u128 cof(u128 t, int k, int i, int v) {  // the table with input i at v, still over k inputs
    u128 x = VAR[i] & full(k);
    if (v) {
        u128 h = t & x;
        return h | (h >> (1 << i));
    }
    u128 l = t & ~x & full(k);
    return l | (l << (1 << i));
}
static u128 drop(u128 t, int k, int i) {  // input i leaves (the table does not depend on it)
    u128 r = 0;
    for (int m = 0; m < (1 << (k - 1)); m++) {
        int a = ((m >> i) << (i + 1)) | (m & ((1 << i) - 1));
        r |= ((t >> a) & 1) << m;
    }
    return r;
}
struct Cube {
    int8_t v[7];
};  // 0, 1, or 2: free
static void isop(u128 on, u128 dc_on, int k, int top, vector<Cube> &out, u128 &cov) {  // cover of on, inside dc_on (Minato)
    if (!on) {
        cov = 0;
        return;
    }
    if (dc_on == full(k)) {
        Cube c;
        memset(c.v, 2, 7);
        out.push_back(c);
        cov = full(k);
        return;
    }
    int i = top - 1;
    while (i >= 0 && cof(on, k, i, 0) == cof(on, k, i, 1) && cof(dc_on, k, i, 0) == cof(dc_on, k, i, 1)) i--;
    u128 on0 = cof(on, k, i, 0), on1 = cof(on, k, i, 1), d0 = cof(dc_on, k, i, 0), d1 = cof(dc_on, k, i, 1), c0, c1, c2;
    size_t a = out.size();
    isop(on0 & ~d1, d0, k, i, out, c0);
    for (size_t j = a; j < out.size(); j++) out[j].v[i] = 0;
    a = out.size();
    isop(on1 & ~d0, d1, k, i, out, c1);
    for (size_t j = a; j < out.size(); j++) out[j].v[i] = 1;
    isop((on0 & ~c0) | (on1 & ~c1), d0 & d1, k, i, out, c2);
    u128 x = VAR[i] & full(k);
    cov = (c0 & ~x) | (c1 & x) | c2;
    cov &= full(k);
}
// ---------------------------------------------------------------- the netlist
struct Op {
    int v, h, l;
};
struct Node {
    int k = 0;
    int in[7];
    u128 t = 0;
    bool plain = false, dead = false;
    int out;
    string name;
    vector<Op> prog;
    int topo = 0;
};
struct Reg {
    int p[6];
    string name;
};  // d ena sclr sload asdata q, as literals (net*2+inverted; -1: 0, -2: 1)
static vector<Node> nd;
static vector<Reg> rg;
static vector<char> seen_;
static vector<int> drv;
static vector<vector<int>> fo;
static vector<vector<int>> fr;  // readers: nodes, registers
static vector<string> nn;
static int NN;
// a block whose output follows its inputs without a clock (an MLAB's read port, a multiplier without registers): one a net it drives. It is no logic here, but counts in the order (no loop may go through it) and in time
struct Thru {
    int out, topo;
    double delay;
    vector<int> in;
};
static vector<Thru> th;
static vector<int> thr;
static vector<vector<int>> ft;  // thr: net -> its block or -1; ft: net -> the blocks that read it
static int mkprog(Node &n) {
    n.prog.clear();
    unordered_map<string, int> memo;
    struct R {
        static int go(Node &n, unordered_map<string, int> &memo, u128 t, int k, int i) {
            u128 f = full(k);
            if (t == 0) return 0;
            if (t == f) return 1;
            while (i >= 0 && cof(t, k, i, 0) == cof(t, k, i, 1)) i--;
            string key((char *)&t, 16);
            auto it = memo.find(key);
            if (it != memo.end()) return it->second;
            int h = go(n, memo, cof(t, k, i, 1), k, i - 1), l = go(n, memo, cof(t, k, i, 0), k, i - 1);
            n.prog.push_back({n.in[i], h, l});
            int r = (int)n.prog.size() + 1;
            memo[key] = r;
            return r;
        }
    };
    return R::go(n, memo, n.t, n.k, n.k - 1);
}
static vector<u64> val, bad;
static vector<int> stamp;
static int st = 0;
static vector<u64> tmp;
static inline const u64 *V(int net, bool b) { return b && stamp[net] == st ? &bad[(size_t)net * ST] : &val[(size_t)net * ST]; }
static void run(const vector<Op> &p, u128 t, u64 *out, bool b) {  // the last op is the result; a constant or no op: t says
    if (p.empty()) {
        memset(out, t ? 0xFF : 0, W * 8);
        return;
    }
    if (tmp.size() < (p.size() + 2) * W) tmp.resize((p.size() + 2) * W);
    memset(&tmp[0], 0, W * 8);
    memset(&tmp[W], 0xFF, W * 8);
    for (size_t j = 0; j < p.size(); j++) {
        const u64 *x = V(p[j].v, b), *h = &tmp[(size_t)p[j].h * W], *l = &tmp[(size_t)p[j].l * W];
        u64 *o = j + 1 == p.size() ? out : &tmp[(j + 2) * W];
        for (int w = 0; w < W; w++) o[w] = (x[w] & h[w]) | (~x[w] & l[w]);
    }
}
static vector<int> order_;
static void retopo() {  // topological numbers from scratch, over the logic (numbers below M) and those blocks
    int c = 0, M = (int)nd.size();
    vector<char> s(M + th.size(), 0);
    order_.clear();
    vector<pair<int, int>> stk;
    for (int r = 0; r < (int)s.size(); r++)
        if (!s[r] && (r >= M || !nd[r].dead)) {
            stk.push_back({r, 0});
            s[r] = 1;
            while (!stk.empty()) {
                auto &[n, i] = stk.back();
                bool lg = n < M;
                int k = lg ? nd[n].k : (int)th[n - M].in.size();
                if (i < k) {
                    int x = lg ? nd[n].in[i] : th[n - M].in[i], d = drv[x] >= 0 ? drv[x] : thr[x] >= 0 ? M + thr[x] : -1;
                    i++;
                    if (d >= 0 && !s[d]) {
                        s[d] = 1;
                        stk.push_back({d, 0});
                    }
                } else {
                    if (lg) {
                        nd[n].topo = c++;
                        order_.push_back(n);
                    } else th[n - M].topo = c++;
                    stk.pop_back();
                }
            }
        }
}
static inline u64 L(int lit, int w, bool b) { return lit == -1 ? 0 : lit == -2 ? ~0ull : V(lit >> 1, b)[w] ^ (lit & 1 ? ~0ull : 0); }
static inline u64 nextv(const Reg &r, int w, bool b) {
    u64 e = L(r.p[1], w, b), c = L(r.p[2], w, b), s = L(r.p[3], w, b), q = L(r.p[5], w, false);
    u64 x = (s & L(r.p[4], w, b)) | (~s & L(r.p[0], w, b));
    return (e & ~c & x) | (~e & q);
}
static vector<int> inq, rs_;
static int qs = 0, OBN = 1 << 30;
static void observe(int net, vector<u64> &o) {  // in which patterns does an inversion of the net show?
    st++;
    qs++;
    memset(o.data(), 0, W * 8);
    stamp[net] = st;
    for (int w = 0; w < W; w++) bad[(size_t)net * ST + w] = ~val[(size_t)net * ST + w];
    priority_queue<pair<int, int>, vector<pair<int, int>>, greater<pair<int, int>>> q;
    static vector<int> tr;
    tr.clear();
    auto reach = [&](int x) {
        if (seen_[x])
            for (int w = 0; w < W; w++) o[w] |= bad[(size_t)x * ST + w] ^ val[(size_t)x * ST + w];
        for (int m : fo[x])
            if (inq[m] != qs) {
                inq[m] = qs;
                q.push({nd[m].topo, m});
            }
        for (int r : fr[x])
            if (rs_[r] != qs) {
                rs_[r] = qs;
                tr.push_back(r);
            }
    };
    reach(net);
    vector<u64> t2(W);
    int c = 0;
    while (!q.empty()) {
        if (++c > OBN) {
            while (!q.empty()) {
                int m = q.top().second;
                q.pop();
                for (int j = 0; j < nd[m].k; j++) {
                    int x = nd[m].in[j];
                    if (stamp[x] == st)
                        for (int w = 0; w < W; w++) o[w] |= bad[(size_t)x * ST + w] ^ val[(size_t)x * ST + w];
                }
            }
            break;
        }  // far enough: what gets here counts as seen
        int m = q.top().second;
        q.pop();
        run(nd[m].prog, nd[m].t, t2.data(), true);
        int x = nd[m].out;
        bool df = false;
        for (int w = 0; w < W; w++)
            if (t2[w] != val[(size_t)x * ST + w]) {
                df = true;
                break;
            }
        if (!df) continue;
        memcpy(&bad[(size_t)x * ST], t2.data(), W * 8);
        stamp[x] = st;
        reach(x);
    }
    for (int r : tr)
        for (int w = 0; w < W; w++)
            if (o[w] != ~0ull) o[w] |= nextv(rg[r], w, true) ^ nextv(rg[r], w, false);
}
// ---------------------------------------------------------------- a small SAT solver (watched literals, first implication point, restarts)
struct Sat {
    vector<vector<int>> cl;
    vector<vector<int>> wt;
    vector<int8_t> as;
    vector<int> lev, rea, trail, lim;
    vector<double> act;
    vector<int8_t> ph;
    vector<char> sn;
    double inc = 1;
    size_t qh = 0;
    bool ok = true;
    vector<int> heap, pos;
    long confl = 0, work = 0, most = 1L << 60;
    int nv() { return (int)as.size(); }
    bool lt(int a, int b) { return act[a] > act[b]; }
    void up(int i) {
        int x = heap[i];
        while (i) {
            int p = (i - 1) >> 1;
            if (!lt(x, heap[p])) break;
            heap[i] = heap[p];
            pos[heap[i]] = i;
            i = p;
        }
        heap[i] = x;
        pos[x] = i;
    }
    void dn(int i) {
        int x = heap[i], n = (int)heap.size();
        for (;;) {
            int c = 2 * i + 1;
            if (c >= n) break;
            if (c + 1 < n && lt(heap[c + 1], heap[c])) c++;
            if (!lt(heap[c], x)) break;
            heap[i] = heap[c];
            pos[heap[i]] = i;
            i = c;
        }
        heap[i] = x;
        pos[x] = i;
    }
    void ins(int v) {
        if (pos[v] >= 0) return;
        pos[v] = (int)heap.size();
        heap.push_back(v);
        up(pos[v]);
    }
    int var() {
        int v = nv();
        as.push_back(2);
        lev.push_back(0);
        rea.push_back(-1);
        act.push_back(0);
        ph.push_back(0);
        sn.push_back(0);
        wt.emplace_back();
        wt.emplace_back();
        pos.push_back(-1);
        ins(v);
        return v;
    }
    int8_t vl(int l) {
        int8_t a = as[l >> 1];
        return a == 2 ? 2 : a ^ (l & 1);
    }
    void enq(int l, int r) {
        as[l >> 1] = !(l & 1);
        lev[l >> 1] = (int)lim.size();
        rea[l >> 1] = r;
        trail.push_back(l);
    }
    void add(vector<int> c) {
        if (!ok) return;
        sort(c.begin(), c.end());
        c.erase(unique(c.begin(), c.end()), c.end());
        vector<int> d;
        for (size_t i = 0; i < c.size(); i++) {
            if (i + 1 < c.size() && c[i + 1] == (c[i] ^ 1)) return;
            int8_t v = vl(c[i]);
            if (v == 1 && lev[c[i] >> 1] == 0) return;
            if (v == 0 && lev[c[i] >> 1] == 0) continue;
            d.push_back(c[i]);
        }
        if (d.empty()) {
            ok = false;
            return;
        }
        if (d.size() == 1) {
            if (vl(d[0]) == 2) enq(d[0], -1);
            if (prop() >= 0) ok = false;
            return;
        }
        cl.push_back(d);
        int k = (int)cl.size() - 1;
        wt[d[0]].push_back(k);
        wt[d[1]].push_back(k);
    }
    int prop() {
        while (qh < trail.size()) {
            int f = trail[qh++] ^ 1;
            auto &w = wt[f];
            size_t i = 0, j = 0;
            work += w.size();
            while (i < w.size()) {
                int k = w[i++];
                auto &c = cl[k];
                if (c[0] == f) swap(c[0], c[1]);
                if (vl(c[0]) == 1) {
                    w[j++] = k;
                    continue;
                }
                bool fd = false;
                for (size_t x = 2; x < c.size(); x++)
                    if (vl(c[x]) != 0) {
                        swap(c[1], c[x]);
                        wt[c[1]].push_back(k);
                        fd = true;
                        break;
                    }
                if (fd) continue;
                w[j++] = k;
                if (vl(c[0]) == 0) {
                    while (i < w.size()) w[j++] = w[i++];
                    w.resize(j);
                    return k;
                }
                enq(c[0], k);
            }
            w.resize(j);
        }
        return -1;
    }
    void bump(int v) {
        if ((act[v] += inc) > 1e100) {
            for (auto &a : act) a *= 1e-100;
            inc *= 1e-100;
        }
        if (pos[v] >= 0) up(pos[v]);
    }
    void back(int l) {
        if ((int)lim.size() <= l) return;
        for (int i = (int)trail.size() - 1; i >= lim[l]; i--) {
            int v = trail[i] >> 1;
            ph[v] = as[v];
            as[v] = 2;
            rea[v] = -1;
            ins(v);
        }
        trail.resize(lim[l]);
        lim.resize(l);
        qh = trail.size();
    }
    int solve(const vector<int> &am, long maxc) {  // 1: a model (as), 0: none, -1: not decided
        if (!ok) return 0;
        back(0);
        if (prop() >= 0) {
            ok = false;
            return 0;
        }
        long c0 = confl, nr = 100, cr = 0;
        for (;;) {
            int k = prop();
            if (k >= 0) {
                confl++;
                cr++;
                if (lim.empty()) {
                    ok = false;
                    return 0;
                }
                vector<int> lr(1);
                int pc = 0, p = -1, ix = (int)trail.size() - 1;
                vector<int> cls;
                do {
                    auto &c = cl[k];
                    for (int q : c)
                        if (q != p && !sn[q >> 1] && lev[q >> 1] > 0) {
                            sn[q >> 1] = 1;
                            cls.push_back(q >> 1);
                            bump(q >> 1);
                            if (lev[q >> 1] >= (int)lim.size()) pc++;
                            else lr.push_back(q);
                        }
                    while (!sn[trail[ix] >> 1]) ix--;
                    p = trail[ix--];
                    k = rea[p >> 1];
                    sn[p >> 1] = 0;
                    pc--;
                } while (pc > 0);
                lr[0] = p ^ 1;
                for (int v : cls) sn[v] = 0;
                int bl = 0;
                if (lr.size() > 1) {
                    int m = 1;
                    for (size_t i = 2; i < lr.size(); i++)
                        if (lev[lr[i] >> 1] > lev[lr[m] >> 1]) m = (int)i;
                    swap(lr[1], lr[m]);
                    bl = lev[lr[1] >> 1];
                }
                back(bl);
                if (lr.size() == 1) enq(lr[0], -1);
                else {
                    cl.push_back(lr);
                    int n = (int)cl.size() - 1;
                    wt[lr[0]].push_back(n);
                    wt[lr[1]].push_back(n);
                    enq(lr[0], n);
                }
                inc /= 0.95;
                if (confl - c0 > maxc || work > most) {
                    back(0);
                    return -1;
                }
                continue;
            }
            if (cr > nr) {
                cr = 0;
                nr = nr * 3 / 2;
                back(0);
                continue;
            }
            if (lim.size() < am.size()) {
                int l = am[lim.size()];
                int8_t v = vl(l);
                if (v == 0) {
                    back(0);
                    return 0;
                }
                lim.push_back((int)trail.size());
                if (v == 2) enq(l, -1);
                continue;
            }
            int v = -1;
            while (!heap.empty()) {
                int x = heap[0];
                int y = heap.back();
                heap.pop_back();
                pos[x] = -1;
                if (!heap.empty() && x != y) {
                    heap[0] = y;
                    pos[y] = 0;
                    dn(0);
                }
                if (as[x] == 2) {
                    v = x;
                    break;
                }
            }
            if (v < 0) return 1;
            lim.push_back((int)trail.size());
            enq(v * 2 + (ph[v] == 1 ? 0 : 1), -1);
        }
    }
};
static void clauses(Sat &S, u128 t, int k, const vector<int> &il, int o) {  // o <-> t(il); o = -9: only "t is 1"
    vector<Cube> c;
    u128 cov;
    isop(t, t, k, k, c, cov);
    vector<Cube> d;
    isop(full(k) & ~t, full(k) & ~t, k, k, d, cov);
    for (auto &q : c)
        if (o != -9) {
            vector<int> x{o};
            for (int i = 0; i < k; i++)
                if (q.v[i] != 2) x.push_back(il[i] ^ (q.v[i] ? 1 : 0));
            S.add(x);
        }
    for (auto &q : d) {
        vector<int> x;
        if (o != -9) x.push_back(o ^ 1);
        for (int i = 0; i < k; i++)
            if (q.v[i] != 2) x.push_back(il[i] ^ (q.v[i] ? 1 : 0));
        S.add(x);
    }
}

static double PR(int k) { return k >= 7 ? 1.0 : k == 6 ? .9 : k == 5 ? .65 : k >= 1 ? .28 : 0; }
static long WORK = 4000000;
struct Win {  // the logic round one cell as clauses: is a new function of other nets seen anywhere?
    Sat S;
    unordered_map<int, int> gv, bl;
    int n, MT, MF;
    vector<int> need;
    unordered_map<int, char> hav, tin;
    size_t at = 0;
    int F = 0;
    bool cutT = false, cutF = false;
    int g(int x) {
        auto it = gv.find(x);
        if (it != gv.end()) return it->second;
        int v = S.var();
        gv[x] = v;
        return v;
    }
    void want(int x) {
        if (!hav.count(x)) {
            hav[x] = 1;
            need.push_back(x);
        }
    }
    void grow() {
        for (; at < need.size(); at++) {
            int d = drv[need[at]];
            if (d < 0) continue;
            if (!tin.count(d) && d != n && (F >= MF || !nd[d].plain)) {
                cutF = true;
                continue;
            }
            F++;
            vector<int> il;
            for (int j = 0; j < nd[d].k; j++) {
                want(nd[d].in[j]);
                il.push_back(g(nd[d].in[j]) * 2);
            }
            clauses(S, nd[d].t, nd[d].k, il, g(nd[d].out) * 2);
        }
    }
    int B(int x) {
        auto it = bl.find(x);
        return it == bl.end() ? g(x) * 2 : it->second;
    }
    Win(int n_, int mt, int mf) : n(n_), MT(mt), MF(mf) {
        vector<int> T, nets{nd[n].out}, obsn, regs;
        unordered_map<int, char> rin;
        for (size_t i = 0; i < nets.size(); i++) {
            int x = nets[i];
            bool cut = false;
            for (int m : fo[x]) {
                if (tin.count(m)) continue;
                if ((int)T.size() >= MT) {
                    cut = true;
                    continue;
                }
                tin[m] = 1;
                T.push_back(m);
                nets.push_back(nd[m].out);
            }
            if (cut) cutT = true;
            if (cut || seen_[x]) obsn.push_back(x);
            for (int r : fr[x])
                if (!rin.count(r)) {
                    rin[r] = 1;
                    regs.push_back(r);
                }
        }
        want(nd[n].out);
        for (int j = 0; j < nd[n].k; j++) want(nd[n].in[j]);
        for (int m : T) {
            want(nd[m].out);
            for (int j = 0; j < nd[m].k; j++) want(nd[m].in[j]);
        }
        for (int r : regs)
            for (int j = 0; j < 6; j++)
                if (rg[r].p[j] >= 0) want(rg[r].p[j] >> 1);
        grow();
        bl[nd[n].out] = g(nd[n].out) * 2 + 1;
        for (int m : T) bl[nd[m].out] = S.var() * 2;
        for (int m : T) {
            vector<int> il;
            for (int j = 0; j < nd[m].k; j++) il.push_back(B(nd[m].in[j]));
            clauses(S, nd[m].t, nd[m].k, il, B(nd[m].out));
        }
        int one = S.var() * 2;
        S.add({one});
        vector<int> dif;
        auto lit = [&](int l, bool b) { return l == -1 ? one ^ 1 : l == -2 ? one : (b ? B(l >> 1) : g(l >> 1) * 2) ^ (l & 1); };
        auto xr = [&](int a, int b) {
            int d = S.var() * 2;
            S.add({d ^ 1, a, b});
            S.add({d ^ 1, a ^ 1, b ^ 1});
            dif.push_back(d);
        };
        for (int x : obsn) xr(g(x) * 2, B(x));
        for (int r : regs) {
            int nx[2];
            for (int b = 0; b < 2; b++) {
                int d = lit(rg[r].p[0], b), e = lit(rg[r].p[1], b), c = lit(rg[r].p[2], b), s = lit(rg[r].p[3], b), a = lit(rg[r].p[4], b),
                    qq = lit(rg[r].p[5], false), m = S.var() * 2, z = S.var() * 2;
                S.add({s ^ 1, a ^ 1, m});
                S.add({s ^ 1, a, m ^ 1});
                S.add({s, d ^ 1, m});
                S.add({s, d, m ^ 1});
                S.add({e, qq ^ 1, z});
                S.add({e, qq, z ^ 1});
                S.add({e ^ 1, c ^ 1, z ^ 1});
                S.add({e ^ 1, c, m ^ 1, z});
                S.add({e ^ 1, m, z ^ 1});
                nx[b] = z;
            }
            xr(nx[0], nx[1]);
        }
        S.add(dif);
    }
    // 0: nobody can tell the function h of nets p from the cell's own; 1: a state in which someone can (the model stays in S.as until back(0)); -1: not decided
    int ask(const vector<int> &p, u128 h, long maxc) {
        for (int x : p) want(x);
        grow();
        int D = S.var() * 2, o = g(nd[n].out) * 2, k = (int)p.size();
        vector<int> il;
        for (int x : p) il.push_back(g(x) * 2);
        vector<Cube> c, d;
        u128 cov;
        isop(h, h, k, k, c, cov);
        isop(full(k) & ~h, full(k) & ~h, k, k, d, cov);
        for (auto &q : c) {
            vector<int> x{D ^ 1, o ^ 1};
            for (int i = 0; i < k; i++)
                if (q.v[i] != 2) x.push_back(il[i] ^ (q.v[i] ? 1 : 0));
            S.add(x);
        }
        for (auto &q : d) {
            vector<int> x{D ^ 1, o};
            for (int i = 0; i < k; i++)
                if (q.v[i] != 2) x.push_back(il[i] ^ (q.v[i] ? 1 : 0));
            S.add(x);
        }
        S.most = S.work + WORK;
        return S.solve({D}, maxc);
    }
};

// ---------------------------------------------------------------- time: the estimate of remap.py (sooner.py's Smooth, its delays and its smooth maximum), and what each end can bear
struct End {
    double m;
    bool d;
};  // how late, from the net's side; whether it is a register's d (its wire costs nothing where nothing else reads the net)
static vector<vector<End>> ends_;
static vector<double> tim, cap, lim, req;   // lim: a net's latest time for deep.py (it may get more readers, unlike one with a cap)
static vector<char> carry, first_;
static vector<int> other, np;  // np: a net's plain readers, other: the rest
static const double PINS[7] = {.10, .29, .50, .55, .66, .69, .69}, SPREAD = .3, INTO = 1.0, BIT = .03, OUTOF = .40;
static double wire(int b, int n) { return first_[b] ? 0 : n <= 1 ? .60 : .85 + .12 * log2((double)n); }
static double soft(const double *v, int n) {
    if (!n) return -1e6;
    double m = *max_element(v, v + n), s = 0;
    for (int i = 0; i < n; i++)
        if (v[i] > m - 6 * SPREAD) s += exp((v[i] - m) / SPREAD);
    return m + SPREAD * log(s);
}
static double risk(double m) { return exp((1 - max(m, -1.0)) / .65) + 25 * max(0.0, -1 - m); }
static vector<double> nt;
static vector<int> nts, nfn, nfs, inT;
static int tst = 0;  // a trial's own times and readers, where they differ
static inline double T(int b) { return nts[b] == tst ? nt[b] : tim[b]; }
static inline int fan(int b) { return other[b] + np[b]; }
static inline int fn(int b) { return nfs[b] == tst ? nfn[b] : fan(b); }
static double ready(int v, const int *in, int k) {  // when the output of vertex v is there; in: its nets
    static vector<double> x;
    x.clear();
    int M = (int)nd.size();
    if (v < M && nd[v].plain) {
        for (int j = 0; j < k; j++) x.push_back(T(in[j]) + wire(in[j], fn(in[j])));
        sort(x.begin(), x.end(), greater<double>());
        for (int j = 0; j < k; j++) x[j] += PINS[min(j, 6)];
        return soft(x.data(), k);
    }
    if (v >= M) {
        for (int j = 0; j < k; j++) x.push_back(T(in[j]) + wire(in[j], fn(in[j])));
        return soft(x.data(), k) + th[v - M].delay;
    }
    bool last = carry[nd[v].out];
    for (int j = 0; j < k; j++) x.push_back(carry[in[j]] ? T(in[j]) + (last ? BIT : OUTOF) : T(in[j]) + wire(in[j], fn(in[j])) + INTO + (last ? 0 : OUTOF));
    return soft(x.data(), k);
}
static double ready(int v) {
    int M = (int)nd.size();
    return v < M ? ready(v, nd[v].in, nd[v].k) : ready(v, th[v - M].in.data(), (int)th[v - M].in.size());
}
static double worth(int b, double t, int n) {
    if (ends_[b].empty()) return 0;
    double w = t + wire(b, n), s = 0;
    bool own = drv[b] >= 0 && n == 1;
    for (auto &e : ends_[b]) s += risk(e.m - (e.d && own ? t : w));
    return s;
}
static int vtopo(int v) {
    int M = (int)nd.size();
    return v < M ? nd[v].topo : th[v - M].topo;
}
typedef priority_queue<pair<int, int>, vector<pair<int, int>>, greater<pair<int, int>>> Line;
static vector<int> tnets;
// from the vertices in q on, what gets another time by more than eps goes into the trial's; false: too far for a look
static bool flow(Line &q, double eps, int most, int root, const int *rin, int rk) {
    int M = (int)nd.size(), c = 0;
    while (!q.empty()) {
        int v = q.top().second;
        q.pop();
        if (++c > most) return false;
        double a = v == root ? ready(v, rin, rk) : ready(v);
        int b = v < M ? nd[v].out : th[v - M].out;
        if (fabs(a - tim[b]) < eps) continue;
        if (nts[b] != tst) {
            nts[b] = tst;
            if (nfs[b] != tst) tnets.push_back(b);
        }
        nt[b] = a;
        for (int m : fo[b])
            if (!nd[m].dead && inT[m] != tst) {
                inT[m] = tst;
                q.push({nd[m].topo, m});
            }
        for (int m : ft[b])
            if (inT[M + m] != tst) {
                inT[M + m] = tst;
                q.push({th[m].topo, M + m});
            }
    }
    return true;
}
// cell n reads p instead, and the cells in "go" leave: how much the sum of the risks of all ends changes. false: a net gets later that must not
static bool trial(int n, const vector<int> &p, const vector<int> &go, double &dr) {
    tst++;
    tnets.clear();
    int M = (int)nd.size();
    Line q;
    dr = 0;
    auto more = [&](int x, int d) {
        if (nfs[x] != tst) {
            nfs[x] = tst;
            nfn[x] = fan(x);
            tnets.push_back(x);
        }
        nfn[x] += d;
    };
    for (int j = 0; j < nd[n].k; j++)
        if (find(p.begin(), p.end(), nd[n].in[j]) == p.end()) more(nd[n].in[j], -1);
    for (int x : p)
        if (find(nd[n].in, nd[n].in + nd[n].k, x) == nd[n].in + nd[n].k) more(x, 1);
    for (int d : go) {
        inT[d] = tst;
        for (int j = 0; j < nd[d].k; j++) more(nd[d].in[j], -1);
    }
    inT[n] = tst;
    q.push({nd[n].topo, n});
    vector<int> f = tnets;
    for (int x : f) {
        if (nfn[x] > fan(x) && cap[x] < 1e8) return false;
        if (fabs(wire(x, nfn[x]) - wire(x, fan(x))) < .003) continue;
        for (int m : fo[x])
            if (!nd[m].dead && inT[m] != tst) {
                inT[m] = tst;
                q.push({nd[m].topo, m});
            }
        for (int m : ft[x])
            if (inT[M + m] != tst) {
                inT[M + m] = tst;
                q.push({th[m].topo, M + m});
            }
    }
    if (!flow(q, .003, 4000, n, p.data(), (int)p.size())) return false;
    for (int b : tnets) {
        if (nts[b] == tst && nt[b] > min(cap[b], lim[b]) + 1e-4) return false;
        dr += worth(b, T(b), fn(b)) - worth(b, tim[b], fan(b));
    }
    return true;
}
// how much the sum of the risks rises with each net's time (backwards through the smooth maximum), and from it a quick look at a change: the wires that get another
// length and cell n's new time, each times that. The exact one follows for the change that is taken
static vector<double> gr;
static void slopes() {
    int M = (int)nd.size();
    gr.assign(NN, 0);
    vector<pair<int, int>> v;
    for (int n = 0; n < M; n++)
        if (!nd[n].dead) v.push_back({nd[n].topo, n});
    for (size_t i = 0; i < th.size(); i++) v.push_back({th[i].topo, M + (int)i});
    sort(v.begin(), v.end());
    for (int b = 0; b < NN; b++) {
        if (!ends_[b].empty()) gr[b] = max(0.0, (worth(b, tim[b] + .01, fan(b)) - worth(b, tim[b], fan(b))) * 100);
        if (cap[b] < 1e8) gr[b] += 200;
    }
    vector<double> x, w;
    for (size_t a = v.size(); a-- > 0;) {
        int n = v[a].second;
        bool lg = n < M;
        int b = lg ? nd[n].out : th[n - M].out, k = lg ? nd[n].k : (int)th[n - M].in.size();
        const int *in = lg ? nd[n].in : th[n - M].in.data();
        if (gr[b] < 1e-9 || !k) continue;
        x.resize(k);
        w.resize(k);
        bool pl = lg && nd[n].plain, last = lg && carry[b];
        for (int j = 0; j < k; j++)
            x[j] =
                !pl && lg && carry[in[j]] ? tim[in[j]] + (last ? BIT : OUTOF) : tim[in[j]] + wire(in[j], fan(in[j])) + (pl || !lg ? 0 : INTO + (last ? 0 : OUTOF));
        if (pl) {
            vector<int> o(k);
            for (int j = 0; j < k; j++) o[j] = j;
            sort(o.begin(), o.end(), [&](int p, int q) { return x[p] > x[q]; });
            for (int j = 0; j < k; j++) x[o[j]] += PINS[min(j, 6)];
        }
        double m = *max_element(x.begin(), x.end()), t = 0;
        for (int j = 0; j < k; j++) t += w[j] = x[j] > m - 6 * SPREAD ? exp((x[j] - m) / SPREAD) : 0;
        for (int j = 0; j < k; j++) gr[in[j]] += gr[b] * w[j] / t;
    }
}
static double quick(int n, const vector<int> &p, const vector<int> &go) {
    tst++;
    double dr = 0;
    vector<int> t;
    auto more = [&](int x, int d) {
        if (nfs[x] != tst) {
            nfs[x] = tst;
            nfn[x] = fan(x);
            t.push_back(x);
        }
        nfn[x] += d;
    };
    for (int j = 0; j < nd[n].k; j++)
        if (find(p.begin(), p.end(), nd[n].in[j]) == p.end()) more(nd[n].in[j], -1);
    for (int x : p)
        if (find(nd[n].in, nd[n].in + nd[n].k, x) == nd[n].in + nd[n].k) more(x, 1);
    for (int d : go)
        for (int j = 0; j < nd[d].k; j++) more(nd[d].in[j], -1);
    for (int x : t) dr += gr[x] * (wire(x, nfn[x]) - wire(x, fan(x)));
    int b = nd[n].out;
    double a = ready(n, p.data(), (int)p.size()) - tim[b];
    return dr + (a > 0 ? max(gr[b] * a, ends_[b].empty() ? 0.0 : worth(b, tim[b] + a, fan(b)) - worth(b, tim[b], fan(b))) : gr[b] * a);
}
static double PRISK = .2;  // how much risk an ALM saved may bring
static int ROUND = 360;    // cells looked at before what was found is put in
struct Prop {
    int n = -1, kind = 0;
    double gain = 0;
    vector<int> p;
    u128 h = 0;
    vector<int> win;
};  // cell n takes function h of nets p; win: the cells the proof looked at
static vector<u64> dom;  // the clocks behind a net
static vector<char> never_, may_, fix_;  // nets no new cell may read; that can be unknown (xrob.py); whose cell stays
static int WS, NC, OFFMAX, LEV;
static bool KEEPX;
static long MAXC, CAP;
static long nask = 0, nno = 0, nund = 0, nlate = 0;
static bool unread(int net) { return fo[net].empty() && fr[net].empty() && !seen_[net]; }
// what goes when cell n lets the nets in "off" go: the cells that only they need
static double mffc(const vector<int> &off, vector<int> *who) {
    unordered_map<int, int> c;
    double p = 0;
    vector<int> q;
    auto let = [&](int x) {
        int d = drv[x];
        if (d < 0 || !nd[d].plain || seen_[x] || !fr[x].empty()) return;
        if (++c[x] == (int)fo[x].size()) {
            p += PR(nd[d].k);
            if (who) who->push_back(d);
            for (int j = 0; j < nd[d].k; j++) q.push_back(nd[d].in[j]);
        }
    };
    for (int x : off) let(x);
    for (size_t i = 0; i < q.size() && i < 400; i++) let(q[i]);
    return p;
}
static bool judge(int n, Prop &out) {  // the best change of one cell that holds, on the netlist as it stands
    if (nd[n].dead || !nd[n].plain || nd[n].k < 2 || nd[n].k > 7 || fix_[nd[n].out]) return false;
    if (KEEPX)
        for (int j = 0; j < nd[n].k; j++)
            if (may_[nd[n].in[j]]) return false;
    static vector<u64> o;
    o.resize(ST);
    W = WS;
    observe(nd[n].out, o);
    st++;
    const u64 *F = &val[(size_t)nd[n].out * ST];
    int k = nd[n].k;
    struct Op1 {
        double gain;
        int kind;
        vector<int> p;
    };
    vector<Op1> ops;
    vector<int> base(nd[n].in, nd[n].in + k);
    auto split = [&](const vector<int> &p, u128 &on, u128 &off) {
        int q = (int)p.size();
        on = off = 0;
        for (int w = 0; w < W; w++) {
            u64 a[65];
            a[0] = o[w];
            if (!a[0]) continue;
            int c = 1;
            for (int i = q - 1; i >= 0; i--) {
                u64 x = val[(size_t)p[i] * ST + w];
                for (int j = c - 1; j >= 0; j--) {
                    a[2 * j + 1] = a[j] & x;
                    a[2 * j] = a[j] & ~x;
                }
                c *= 2;
            }
            for (int j = 0; j < c; j++) {
                if (a[j] & F[w]) on |= (u128)1 << j;
                if (a[j] & ~F[w]) off |= (u128)1 << j;
            }
            if (on & off) return false;
        }
        return true;
    };
    {
        u128 on, off;
        for (int i = 0; i < k; i++) {
            vector<int> p = base;
            p.erase(p.begin() + i);
            if (split(p, on, off)) ops.push_back({PR(k) - PR(k - 1) + mffc({base[i]}, 0), 0, p});
        }
    }
    {
        vector<int> cand;
        unordered_map<int, char> in;
        double amax = max(tim[nd[n].out], req[nd[n].out]);
        int up = nd[n].topo;
        auto put = [&](int x) {
            if (in.count(x)) return;
            in[x] = 1;
            if (carry[x] || may_[x] || never_[x]) return;
            int d = drv[x];
            if (d >= 0 ? nd[d].topo >= up || nd[d].dead : thr[x] >= 0 && th[thr[x]].topo >= up) return;
            if (tim[x] + wire(x, fan(x) + 1) + PINS[0] > amax || (dom[x] & ~dom[nd[n].out])) return;
            cand.push_back(x);
        };
        for (int x : base) in[x] = 1;
        in[nd[n].out] = 1;
        vector<int> fr0 = base;
        for (int l = 0; l < LEV && (int)cand.size() < NC; l++) {
            vector<int> nx;
            for (int x : fr0) {
                int d = drv[x];
                if (d >= 0)
                    for (int j = 0; j < nd[d].k; j++) {
                        nx.push_back(nd[d].in[j]);
                        put(nd[d].in[j]);
                    }
                if (fo[x].size() <= 60)
                    for (int m : fo[x]) {
                        put(nd[m].out);
                        if (l < 1)
                            for (int j = 0; j < nd[m].k; j++) put(nd[m].in[j]);
                    }
                if ((int)cand.size() >= NC) break;
            }
            fr0 = nx;
            if ((int)fr0.size() > NC) fr0.resize(NC);
        }
        static vector<vector<u64>> P1(64, vector<u64>(4096)), P0(64, vector<u64>(4096));
        auto two = [&](vector<int> off) {
            if (k - (int)off.size() + 1 > 6) return;    // (a cell of seven inputs is a multiplexer of two of five: another input for one of its own doesn't fit it)
            vector<int> p;
            for (int x : base)
                if (find(off.begin(), off.end(), x) == off.end()) p.push_back(x);
            vector<int> who;
            double gain = PR(k) - PR(k - (int)off.size() + 1) + mffc(off, &who);
            if (gain < 0.2 || p.size() > 5) return;  // (a cell of seven inputs has a table of its own kind; none is made here)
            int q = (int)p.size();
            vector<int> torn;
            for (int a = 0; a < (1 << q); a++) {
                u64 s1 = 0, s0 = 0;
                u64 *x = P1[a].data(), *y = P0[a].data();
                for (int w = 0; w < W; w++) {
                    u64 z = o[w];
                    for (int i = 0; i < q; i++) {
                        u64 v = val[(size_t)p[i] * ST + w];
                        z &= a >> i & 1 ? v : ~v;
                    }
                    x[w] = z & F[w];
                    y[w] = z & ~F[w];
                    s1 |= x[w];
                    s0 |= y[w];
                }
                if (s1 && s0) torn.push_back(a);
            }
            if (torn.empty()) return;
            unordered_map<int, char> w0;
            for (int d : who) w0[nd[d].out] = 1;
            int found = 0;
            for (int x : cand) {
                if (w0.count(x) || found >= 4) continue;
                const u64 *v = &val[(size_t)x * ST];
                bool good = true;
                for (int a : torn) {
                    bool b1 = false, b0 = false, c1 = false, c0 = false;
                    const u64 *y1 = P1[a].data(), *y0 = P0[a].data();
                    for (int w = 0; w < W; w++) {
                        b1 |= (y1[w] & v[w]) != 0;
                        b0 |= (y1[w] & ~v[w]) != 0;
                        c1 |= (y0[w] & v[w]) != 0;
                        c0 |= (y0[w] & ~v[w]) != 0;
                        if ((b1 && c1) || (b0 && c0)) {
                            good = false;
                            break;
                        }
                    }
                    if (!good) break;
                }
                if (good) {
                    vector<int> z = p;
                    z.push_back(x);
                    ops.push_back({gain, (int)off.size(), z});
                    found++;
                }
            }
        };
        for (int m = 1; m < (1 << k); m++) {
            int c = __builtin_popcount(m);
            if (c > OFFMAX && c < k) continue;
            vector<int> off;
            for (int i = 0; i < k; i++)
                if (m >> i & 1) off.push_back(base[i]);
            two(off);
        }
    }
    W = ST;
    if (ops.empty()) return false;
    observe(nd[n].out, o);
    st++;
    stable_sort(ops.begin(), ops.end(), [](const Op1 &a, const Op1 &b) { return a.gain > b.gain; });
    Win *win = 0;
    int tier = 0;
    long used = 0;
    bool ok = false;
    for (auto &op : ops) {
        if (ok || used > CAP) break;
        if (op.gain < 0.01 && op.kind) continue;
        u128 on, off;
        if (!split(op.p, on, off)) continue;
        {
            vector<int> gone, go;
            double dr;
            for (int x : base)
                if (find(op.p.begin(), op.p.end(), x) == op.p.end()) gone.push_back(x);
            mffc(gone, &go);
            dr = quick(n, op.p, go);
            if (dr > PRISK * op.gain) {
                nlate++;
                continue;
            }
        }
        int q = (int)op.p.size();
        for (int lev = tier; lev < 2 && !ok && used <= CAP; lev++) {
            if (!win || tier != lev) {
                delete win;
                win = lev ? new Win(n, 1500, 6000) : new Win(n, 120, 600);
                tier = lev;
            }
            u128 on1 = on, off1 = off;
            int res = -1;
            for (int it = 0; it < 64 && used <= CAP; it++) {
                u128 a = on1, b = off1;
                for (int i = 0; i < q; i++) {
                    u128 a0 = cof(a, q, i, 0) | cof(a, q, i, 1), b0 = cof(b, q, i, 0) | cof(b, q, i, 1);
                    if (!(a0 & b0)) {
                        a = a0;
                        b = b0;
                    }
                }  // the free places: as few inputs as possible
                long w0 = win->S.work;
                int r = win->ask(op.p, a, MAXC);
                used += win->S.work - w0 + 20000;
                nask++;
                if (r == 0) {
                    res = 0;
                    out.n = n;
                    out.kind = op.kind;
                    out.gain = op.gain;
                    out.p = op.p;
                    out.h = a;
                    ok = true;
                    break;
                }
                if (r < 0) {
                    nund++;
                    break;
                }
                nno++;
                int m = 0;
                for (int i = 0; i < q; i++)
                    if (win->S.as[win->g(op.p[i])] == 1) m |= 1 << i;
                bool fv = win->S.as[win->g(nd[n].out)] == 1;
                win->S.back(0);
                (fv ? on1 : off1) |= (u128)1 << m;
                if (on1 & off1) {
                    res = 1;
                    break;
                }
            }
            if (res == 1 && !win->cutF && !win->cutT) break;
        }
    }
    if (ok) {
        out.win.clear();
        out.win.push_back(n);
        for (auto &x : win->tin) out.win.push_back(x.first);
        for (int x : win->need)
            if (drv[x] >= 0) out.win.push_back(drv[x]);
        vector<int> off;
        for (int x : base)
            if (find(out.p.begin(), out.p.end(), x) == out.p.end()) off.push_back(x);
        mffc(off, &out.win);
        for (int x : off)
            if (drv[x] >= 0) out.win.push_back(drv[x]);
    }
    delete win;
    return ok;
}
int main(int argc, char **argv) {
    auto t0 = chrono::steady_clock::now();
    auto sec = [&] { return chrono::duration<double>(chrono::steady_clock::now() - t0).count(); };
    auto env = [](const char *s, double d) { return getenv(s) ? atof(getenv(s)) : d; };
    for (int i = 0; i < 7; i++) {
        VAR[i] = 0;
        for (int m = 0; m < 128; m++)
            if (m >> i & 1) VAR[i] |= (u128)1 << m;
    }
    ST = W = 1024;
    WS = 256;
    OBN = 600;
    NC = 300;
    LEV = 3;
    MAXC = 1000;
    WORK = 4000000;
    CAP =
        12000000;  // words of patterns, those used to look with; cells a change is followed through; nets to put in, from how far; conflicts and work a question, work a cell
    OFFMAX = (int)env("NETOPT_OBS_OFF", 6);
    PRISK = env("NETOPT_OBS_RISK", .2);
    KEEPX = env("NETOPT_OBS_KEEPX", 0) != 0;
    int PASSES = (int)env("NETOPT_OBS_PASSES", 2), JOBS = max(1, (int)env("NETOPT_WORKERS", 4));
    FILE *f = fopen(argv[1], "r");
    static char buf[1 << 16];
    vector<int> os, fx, mx;
    struct Src {
        int i, f;
        double t;
        u64 c;
    };
    struct Say {
        char c;
        int i, d = 0;
        double v = 0;
    };
    vector<Src> src;
    vector<Say> say;
    while (fgets(buf, sizeof buf, f)) {
        char *p = strtok(buf, " \n");
        if (!p) continue;
        if (*p == 'N') {
            Node n;
            n.out = atoi(strtok(0, " "));
            n.k = atoi(strtok(0, " "));
            for (int i = 0; i < n.k; i++) n.in[i] = atoi(strtok(0, " "));
            p = strtok(0, " ");
            for (; *p; p++) n.t = n.t << 4 | (u128)(*p <= '9' ? *p - '0' : *p - 'a' + 10);
            n.plain = atoi(strtok(0, " "));
            n.name = strtok(0, "\n");
            nd.push_back(n);
        } else if (*p == 'R') {
            Reg r;
            for (int i = 0; i < 6; i++) r.p[i] = atoi(strtok(0, " "));
            r.name = strtok(0, "\n");
            rg.push_back(r);
        } else if (*p == 'O') os.push_back(atoi(strtok(0, " \n")));
        else if (*p == 'F') fx.push_back(atoi(strtok(0, " \n")));
        else if (*p == 'M') mx.push_back(atoi(strtok(0, " \n")));
        else if (*p == 'Z') NN = atoi(strtok(0, " \n"));
        else if (*p == 'A') {
            Src x;
            x.i = atoi(strtok(0, " "));
            x.t = atof(strtok(0, " "));
            x.c = strtoull(strtok(0, " "), 0, 10);
            x.f = atoi(strtok(0, " \n"));
            src.push_back(x);
        } else if (*p == 'T') {
            Thru x;
            x.topo = 0;
            x.out = atoi(strtok(0, " "));
            x.delay = atof(strtok(0, " "));
            int k = atoi(strtok(0, " \n"));
            for (int i = 0; i < k; i++) x.in.push_back(atoi(strtok(0, " \n")));
            th.push_back(x);
        } else if (*p == 'E' || *p == 'K' || *p == 'D' || *p == 'Q' || *p == 'B' || *p == 'V') {
            Say x;
            x.c = *p;
            x.i = atoi(strtok(0, " \n"));
            if (x.c != 'V') x.v = atof(strtok(0, " \n"));
            if (x.c == 'E') x.d = atoi(strtok(0, " \n"));
            say.push_back(x);
        }
    }
    fclose(f);
    may_.assign(NN, 0);
    fix_.assign(NN, 0);
    for (int x : fx) fix_[x] = 1;
    for (int x : mx) may_[x] = 1;
    seen_.assign(NN, 0);
    for (int o : os) seen_[o] = 1;
    drv.assign(NN, -1);
    fo.resize(NN);
    fr.resize(NN);
    val.resize((size_t)NN * ST);
    bad.resize((size_t)NN * ST);
    stamp.assign(NN, 0);
    inq.assign(nd.size(), 0);
    rs_.assign(rg.size(), 0);
    for (size_t i = 0; i < nd.size(); i++) {
        drv[nd[i].out] = (int)i;
        for (int j = 0; j < nd[i].k; j++) fo[nd[i].in[j]].push_back((int)i);
    }
    for (size_t i = 0; i < rg.size(); i++)
        for (int j = 0; j < 5; j++)
            if (rg[i].p[j] >= 0) {
                auto &x = fr[rg[i].p[j] >> 1];
                if (x.empty() || x.back() != (int)i) x.push_back((int)i);
            }
    vector<Node> orig = nd;
    for (auto &n : nd) mkprog(n);
    thr.assign(NN, -1);
    ft.resize(NN);
    for (size_t i = 0; i < th.size(); i++) {
        thr[th[i].out] = (int)i;
        for (int x : th[i].in) ft[x].push_back((int)i);
    }
    retopo();
    tim.assign(NN, -1e6);
    dom.assign(NN, 0);
    first_.assign(NN, 0);
    never_.assign(NN, 0);
    cap.assign(NN, 1e9);
    lim.assign(NN, 1e9);
    req.assign(NN, -1e6);
    other.assign(NN, 0);
    np.assign(NN, 0);
    ends_.resize(NN);
    nt.assign(NN, 0);
    nts.assign(NN, -1);
    nfn.assign(NN, 0);
    nfs.assign(NN, -1);
    inT.assign(nd.size() + th.size(), -1);
    for (auto &a : src) {
        tim[a.i] = a.t;
        dom[a.i] = a.c;
        first_[a.i] = (char)a.f;
    }
    for (auto &x : say)
        if (x.c == 'E') ends_[x.i].push_back({x.v, x.d != 0});
        else if (x.c == 'K') cap[x.i] = x.v;
        else if (x.c == 'D') lim[x.i] = x.v;
        else if (x.c == 'Q') req[x.i] = x.v;
        else if (x.c == 'B') other[x.i] = (int)x.v;
        else never_[x.i] = 1;
    carry.assign(NN, 0);
    for (auto &n : nd) {
        auto e = [&](const char *s) {
            size_t k = strlen(s);
            return n.name.size() > k && n.name.compare(n.name.size() - k, k, s) == 0;
        };
        if (e(".cout") || e(".shareout")) carry[n.out] = 1;
        if (n.plain)
            for (int j = 0; j < n.k; j++) np[n.in[j]]++;
    }
    auto timing = [&] {
        tst++;
        int M = (int)nd.size();
        vector<pair<int, int>> v;
        for (int n : order_)
            if (!nd[n].dead) v.push_back({nd[n].topo, n});
        for (size_t i = 0; i < th.size(); i++) v.push_back({th[i].topo, M + (int)i});
        sort(v.begin(), v.end());
        for (auto &x : v) {
            int n = x.second;
            if (n >= M) {
                tim[th[n - M].out] = ready(n);
                u64 z = 0;
                for (int y : th[n - M].in) z |= dom[y];
                dom[th[n - M].out] |= z;
            } else {
                tim[nd[n].out] = ready(n);
                u64 z = 0;
                for (int j = 0; j < nd[n].k; j++) z |= dom[nd[n].in[j]];
                dom[nd[n].out] = z;
            }
        }
    };
    auto allrisk = [&] {
        double r = 0;
        for (int b = 0; b < NN; b++) r += worth(b, tim[b], fan(b));
        return r;
    };
    vector<int> ins;
    for (int i = 0; i < NN; i++)
        if (drv[i] < 0) ins.push_back(i);
    {
        FILE *g = fopen((string(argv[1]) + ".names").c_str(), "r");
        while (g && fgets(buf, sizeof buf, g)) {
            buf[strcspn(buf, "\n")] = 0;
            nn.push_back(buf);
        }
        if (g) fclose(g);
    }
    vector<pair<string, int>> bn;
    for (int i : ins) {
        string s = i < (int)nn.size() ? nn[i] : "";
        size_t a = s.rfind('['), b = s.rfind(']');
        bn.push_back({a != string::npos && b != string::npos ? s.substr(0, a) + s.substr(b) : s, i});
    }
    stable_sort(bn.begin(), bn.end(), [](auto &a, auto &b) { return a.first < b.first; });
    vector<vector<int>> buses;
    for (size_t i = 0; i < bn.size(); i++) {
        if (!i || bn[i].first != bn[i - 1].first) buses.push_back({});
        buses.back().push_back(bn[i].second);
    }
    auto patterns = [&] {
        for (auto &b : buses)
            for (int w = 0; w < ST; w++) {
                int mode = rnd() % 8;
                u64 all = rnd(), sel = mode == 0 ? rnd() & rnd() : 0;
                for (int i : b) {
                    u64 r = rnd();
                    if (mode == 1 || mode == 5) r &= rnd() & rnd();
                    else if (mode == 2) r |= rnd() | rnd();
                    else if (mode == 3) r &= rnd() & rnd() & rnd() & rnd();
                    val[(size_t)i * ST + w] = (r & ~sel) | (all & sel);
                }
            }
        for (size_t q = 0; q < buses.size() * ST / 64; q++) {
            auto &a = buses[rnd() % buses.size()], &b = buses[rnd() % buses.size()];
            if (a.size() != b.size() || a.size() < 2) continue;
            int w = rnd() % ST;
            u64 m = rnd();
            for (size_t i = 0; i < a.size(); i++) {
                u64 &x = val[(size_t)b[i] * ST + w];
                x = (x & ~m) | (val[(size_t)a[i] * ST + w] & m);
            }
        }
    };
    auto simall = [&] {
        W = ST;
        st++;
        for (int n : order_)
            if (!nd[n].dead) run(nd[n].prog, nd[n].t, &val[(size_t)nd[n].out * ST], false);
    };
    auto price = [&] {
        double p = 0;
        for (auto &n : nd)
            if (!n.dead && n.plain) p += PR(n.k);
        return p;
    };
    auto hist = [&](const char *s) {
        int h[8] = {0}, a = 0, c = 0;
        for (auto &n : nd)
            if (!n.dead) {
                if (n.plain) h[n.k]++;
                else a++;
            }
        printf("%s: plain cells by inputs", s);
        for (int i = 0; i < 8; i++) {
            printf(" %d:%d", i, h[i]);
            c += h[i];
        }
        printf(" (%d), adder outputs %d; by the placed prices %.1f ALMs\n", c, a, price());
        fflush(stdout);
    };
    hist("before");
    double p0 = price();
    long nun = 0, redo = 0, lost = 0;
    int dead = 0, chg[8] = {0};
    vector<char> touched(nd.size(), 0);
    vector<int> tl_;
    auto touch = [&](int d) {
        if (d >= 0 && !touched[d]) {
            touched[d] = 1;
            tl_.push_back(d);
        }
    };
    vector<int> kill, fch;
    auto sweep = [&](int net) {
        kill.assign(1, net);
        while (!kill.empty()) {
            int x = kill.back();
            kill.pop_back();
            int d = drv[x];
            if (d >= 0) touch(d);
            if (d < 0 || nd[d].dead || !unread(x)) continue;
            nd[d].dead = true;
            dead++;
            for (int j = 0; j < nd[d].k; j++) {
                if (nd[d].plain) {
                    np[nd[d].in[j]]--;
                    fch.push_back(nd[d].in[j]);
                }
                auto &v = fo[nd[d].in[j]];
                auto it = find(v.begin(), v.end(), d);
                if (it != v.end()) v.erase(it);
                kill.push_back(nd[d].in[j]);
            }
        }
    };
    auto ripple = [&](const vector<int> &from) {
        W = ST;
        qs++;
        st++;
        priority_queue<pair<int, int>, vector<pair<int, int>>, greater<pair<int, int>>> q;
        unordered_map<int, char> root;
        for (int n : from)
            if (!nd[n].dead && inq[n] != qs) {
                q.push({nd[n].topo, n});
                inq[n] = qs;
                root[n] = 1;
            }
        vector<u64> t2(ST);
        while (!q.empty()) {
            int m = q.top().second;
            q.pop();
            run(nd[m].prog, nd[m].t, t2.data(), false);
            u64 *v = &val[(size_t)nd[m].out * ST];
            if (!memcmp(v, t2.data(), ST * 8) && !root.count(m)) continue;
            memcpy(v, t2.data(), ST * 8);
            for (int x : fo[nd[m].out])
                if (inq[x] != qs) {
                    inq[x] = qs;
                    q.push({nd[x].topo, x});
                }
        }
    };
    auto setfn = [&](int n, vector<int> p, u128 h) {
        int k = (int)p.size();
        for (int i = 0; i < k;)
            if (cof(h, k, i, 0) == cof(h, k, i, 1)) {
                h = drop(h, k, i);
                p.erase(p.begin() + i);
                k--;
            } else i++;
        vector<int> old(nd[n].in, nd[n].in + nd[n].k);
        touch(n);
        for (int x : p)
            if (find(old.begin(), old.end(), x) == old.end()) {
                fo[x].push_back(n);
                np[x]++;
                fch.push_back(x);
                touch(drv[x]);
            }
        for (int x : old)
            if (find(p.begin(), p.end(), x) == p.end()) {
                auto &w = fo[x];
                w.erase(find(w.begin(), w.end(), n));
                np[x]--;
                fch.push_back(x);
                touch(drv[x]);
            }
        nd[n].k = k;
        nd[n].t = h;
        for (int i = 0; i < k; i++) nd[n].in[i] = p[i];
        mkprog(nd[n]);
        for (int x : old)
            if (find(p.begin(), p.end(), x) == p.end()) sweep(x);
    };
    // a cell that became a constant or a wire goes into its readers (adders keep it)
    auto subst = [&](int n0, vector<int> &ch) {
        vector<int> wl{n0};
        while (!wl.empty()) {
            int n = wl.back();
            wl.pop_back();
            if (nd[n].dead || nd[n].k > 1) continue;
            int x = nd[n].out;
            vector<int> rd = fo[x];
            for (int m : rd) {
                if (nd[m].dead || !nd[m].plain || fix_[nd[m].out]) continue;
                int k = nd[m].k, j = (int)(find(nd[m].in, nd[m].in + k, x) - nd[m].in);
                u128 t = nd[m].t;
                if (j >= k) continue;
                vector<int> p(nd[m].in, nd[m].in + k);
                if (nd[n].k == 0) t = cof(t, k, j, (int)(nd[n].t & 1));
                else {
                    int y = nd[n].in[0];
                    u128 X = VAR[j] & full(k);
                    if ((nd[n].t & 3) == 1) t = (cof(t, k, j, 0) & X) | (cof(t, k, j, 1) & ~X & full(k));
                    int i = (int)(find(p.begin(), p.end(), y) - p.begin());
                    if (i < k) {
                        u128 Y = VAR[i] & full(k);
                        t = (cof(cof(t, k, j, 0), k, i, 0) & ~Y & full(k)) | (cof(cof(t, k, j, 1), k, i, 1) & Y);
                    } else if (k > 6) continue;    // (seven inputs: see judge; such a reader keeps the cell)
                    else p[j] = y;
                }
                setfn(m, p, t);
                ch.push_back(m);
                if (nd[m].k <= 1) wl.push_back(m);
            }
            sweep(x);
        }
    };
    // the times behind what changed: the cells in ch, and the readers of the nets in fch, whose wires changed
    auto retime = [&](const vector<int> &ch) {
        tst++;
        tnets.clear();
        int M = (int)nd.size();
        Line q;
        auto put = [&](int v) {
            if (inT[v] != tst && (v >= M || !nd[v].dead)) {
                inT[v] = tst;
                q.push({vtopo(v), v});
            }
        };
        for (int n : ch) put(n);
        for (int x : fch) {
            for (int m : fo[x]) put(m);
            for (int m : ft[x]) put(M + m);
        }
        fch.clear();
        flow(q, .0005, 1 << 30, -1, 0, 0);
        for (int b : tnets)
            if (nts[b] == tst) tim[b] = nt[b];
    };
    auto apply = [&](const Prop &r) {
        vector<int> gone, go;
        double dr;
        for (int j = 0; j < nd[r.n].k; j++) {
            int x = nd[r.n].in[j];
            if (find(r.p.begin(), r.p.end(), x) == r.p.end()) gone.push_back(x);
        }
        mffc(gone, &go);
        if (!trial(r.n, r.p, go, dr) || dr > PRISK * r.gain + .02) {
            nlate++;
            return false;
        }
        vector<int> ch{r.n};
        setfn(r.n, r.p, r.h);
        if (nd[r.n].k <= 1) subst(r.n, ch);
        ripple(ch);
        retime(ch);
        nun++;
        chg[r.kind]++;
        return true;
    };
    double tl = sec();
    auto *next_ = new (mmap(0, 4096, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0)) atomic<size_t>(0);  // the next cell nobody has
    for (int pass = 0; pass < PASSES; pass++) {
        retopo();
        timing();
        printf("risk of the ends %.1f\n", allrisk());
        patterns();
        simall();
        vector<int> todo;
        for (auto it = order_.rbegin(); it != order_.rend(); ++it)
            if (nd[*it].plain && nd[*it].k >= 2 && nd[*it].k <= 7) todo.push_back(*it);
        for (size_t at = 0; at < todo.size();) {
            // JOBS processes look at a stretch of cells each, on the netlist as it stands; what they prove is applied here, in the order of the list, and proven anew where a change before it touched what the proof looked at
            struct Job {
                int fd;
                pid_t pid;
                string s;
            };
            vector<Job> jb;
            fflush(stdout);
            slopes();
            size_t to = min(todo.size(), at + (size_t)ROUND);
            next_->store(at);
            for (int j = 0; j < JOBS; j++) {
                int fd[2];
                if (pipe(fd)) return 9;
                pid_t c = fork();
                if (c < 0) return 9;
                if (!c) {
                    close(fd[0]);
                    for (auto &x : jb) close(x.fd);
                    string s;
                    nask = nno = nund = nlate = 0;
                    for (size_t i; (i = next_->fetch_add(1)) < to;) {
                        Prop r;
                        if (!judge(todo[i], r)) continue;
                        int h[5] = {(int)i, r.n, r.kind, (int)r.p.size(), (int)r.win.size()};
                        s.append((char *)h, 20);
                        s.append((char *)&r.gain, 8);
                        s.append((char *)&r.h, 16);
                        s.append((char *)r.p.data(), 4 * r.p.size());
                        s.append((char *)r.win.data(), 4 * r.win.size());
                    }
                    int h[5] = {-1, 0, 0, 0, 0};
                    s.append((char *)h, 20);
                    long q[4] = {nask, nno, nund, nlate};
                    s.append((char *)q, 32);
                    size_t k = 0;
                    while (k < s.size()) {
                        ssize_t w = write(fd[1], s.data() + k, s.size() - k);
                        if (w <= 0) _exit(8);
                        k += w;
                    }
                    _exit(0);
                }
                close(fd[1]);
                jb.push_back({fd[0], c, ""});
            }
            at = to;
            size_t open_ = jb.size();
            vector<pollfd> pf;
            for (auto &x : jb) pf.push_back({x.fd, POLLIN, 0});
            while (open_) {
                poll(pf.data(), pf.size(), -1);
                for (size_t i = 0; i < pf.size(); i++)
                    if (pf[i].fd >= 0 && pf[i].revents) {
                        static char b[1 << 16];
                        ssize_t r = read(pf[i].fd, b, sizeof b);
                        if (r > 0) jb[i].s.append(b, r);
                        else {
                            close(pf[i].fd);
                            pf[i].fd = -1;
                            open_--;
                        }
                    }
            }
            for (auto &x : jb) {
                int e;
                waitpid(x.pid, &e, 0);
                if (e) {
                    printf("a worker ended with %d\n", e);
                    return 1;
                }
            }
            for (int d : tl_) touched[d] = 0;
            tl_.clear();
            map<int, Prop> found;  // in the list's order, whichever process had the cell
            for (auto &x : jb) {
                const char *c = x.s.data();
                for (;;) {
                    int h[5];
                    memcpy(h, c, 20);
                    c += 20;
                    if (h[0] < 0) {
                        long q[4];
                        memcpy(q, c, 32);
                        nask += q[0];
                        nno += q[1];
                        nund += q[2];
                        nlate += q[3];
                        break;
                    }
                    Prop &r = found[h[0]];
                    r.n = h[1];
                    r.kind = h[2];
                    memcpy(&r.gain, c, 8);
                    memcpy(&r.h, c + 8, 16);
                    c += 24;
                    r.p.assign((int *)c, (int *)c + h[3]);
                    c += 4 * h[3];
                    r.win.assign((int *)c, (int *)c + h[4]);
                    c += 4 * h[4];
                }
            }
            for (auto &x : found) {
                Prop &r = x.second;
                if (nd[r.n].dead) {
                    lost++;
                    continue;
                }
                bool hit = false;
                for (int d : r.win)
                    if (touched[d]) {
                        hit = true;
                        break;
                    }
                if (hit) {
                    redo++;
                    Prop z;
                    if (!judge(r.n, z)) {
                        lost++;
                        continue;
                    }
                    r = z;
                }
                if (!apply(r)) {
                    lost++;
                    continue;
                }
            }
            if (sec() - tl > 30) {
                tl = sec();
                printf("%.0f s: pass %d, %zu of %zu cells, %ld changes (%d let go, %d one for one, %d one for two, %d for more), %ld proven again, %ld given up, %d "
                       "cells gone; %ld questions, %ld no, %ld not decided; %ld too late; %.1f ALMs less, risk %.1f\n",
                       tl, pass + 1, at, todo.size(), nun, chg[0], chg[1], chg[2], chg[3] + chg[4] + chg[5] + chg[6], redo, lost, dead, nask, nno, nund, nlate,
                       p0 - price(), allrisk());
                fflush(stdout);
            }
        }
        char b[40];
        snprintf(b, 40, "after pass %d", pass + 1);
        hist(b);
        printf("%.0f s: %ld changes (%d let go, %d one for one, %d one for two, %d for more), %ld proven again, %d cells gone, %ld questions, %ld not decided, %ld "
               "too late; %.1f ALMs less, risk %.1f\n",
               sec(), nun, chg[0], chg[1], chg[2], chg[3] + chg[4] + chg[5] + chg[6], redo, dead, nask, nund, nlate, p0 - price(), allrisk());
        fflush(stdout);
    }
    FILE *h = fopen(argv[2], "w");
    for (size_t i = 0; i < nd.size(); i++) {
        auto &a = nd[i], &b = orig[i];
        if (a.dead) {
            fprintf(h, "D\t%s\n", a.name.c_str());
            continue;
        }
        bool same = a.k == b.k && a.t == b.t;
        for (int j = 0; j < a.k && same; j++) same = a.in[j] == b.in[j];
        if (same) continue;
        fprintf(h, "C\t%s\t%d", a.name.c_str(), a.k);
        for (int j = 0; j < a.k; j++) fprintf(h, "\t%s", nn[a.in[j]].c_str());
        fprintf(h, "\t%llx:%llx\n", (unsigned long long)(a.t >> 64), (unsigned long long)a.t);
    }
    fclose(h);
    return 0;
}
