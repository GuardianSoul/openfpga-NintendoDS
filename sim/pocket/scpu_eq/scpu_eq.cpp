// nds_cart_scpu equivalence (sim/pocket/scpu_eq): both caches run their own firmware and serve the same list of
// client reads, each at its own pace (SERV's timing may differ). Every word the client gets must be the ROM's.
// --strict: the client's next read waits until the firmware and host are quiet, which fixes the commands' order
// (a held client versus a read just arriving depends on timing otherwise), and both must send the same APF
// commands in the same order: first block, length, blocks, slots. Without it reads race the firmware. Unwritten SDRAM is
// garbage (as the Pocket's): a firmware trusting an owner or a table it didn't set up fails. A restart halfway
// leaves the reference bits, owners and table of the first run behind.
// --files N: files of 1..N blocks (default 1..6, a quarter 1..40), for long streams
// --dsrom 1: no .ndt, a DS header and FAT in the ROM: the new side's read-ahead fields must equal the plugin's rule
// --trace 1: print the commands and misses
// --pace N: N idle clocks between the client's reads, 2N more per APF command (with 512-byte stream reads, 8 reads
// a block: a command takes a quarter of the time a stream needs for a block, as the Pocket's 4.3 ms per block for
// two streams of half a block a frame)
// --link 1: the host as the Pocket's measured link (docs/sd-probe.md, clk_bus 33.51 MHz): a command of k blocks has its
// first word after 1.77 to 3.95 ms, then a word every 2.13 ms / 1024 in file order, then 0.4 ms to its marker. Without it
// the words also land one by one, in order, at a random pace, the marker after them
// --replay TRACE.csv --rom ROM.nds --first F --last F: the client is a census --cart-trace 1 trace's reads of frames
// F..L from a cold cache (SLOTS 12288; the read-ahead fields preset by the plugin's rule): each starts at its time in
// the trace plus the waits so far, which are printed (tools/mem-replay/cart_stream.py is the model of it)
// --ss N (with --noref 1 --part 1): one in N client reads that leave their block half landed is followed by a save state:
// the client is quiet for up to 20 ms (the save program waits for the end of the card's transfer, not of the block), the
// SDRAM port is slow, the drain falls behind and catches up, the Pocket pauses or fails the command; for a load the state's
// words come through the same drain, and the game goes on at another address, often in the same block
//   Vtb_scpu_eq --seed N --ref ref.bin --new new.bin [--reads N] [--strict 1] [--pace N] [--files N]
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <algorithm>
#include <map>
#include <random>
#include <string>
#include <vector>
#include "Vtb_scpu_eq.h"
#include "verilated.h"
typedef uint32_t u32;
static const u32 TABLE_W = 0x300000, CACHE_W = 0x400000, NDT_W = TABLE_W - 0x400, FW_W = 0x2C0800;
static std::mt19937_64 rng;
static u32 r(u32 n) { return (u32)(rng() % n); }
static std::map<u32, u32> romover;   // --dsrom: the header's and FAT's words
static std::vector<u32> romfile;
static u32 romword(u32 a) { if (!romfile.empty()) return a / 4 < romfile.size() ? romfile[a / 4] : 0; auto i = romover.find(a); return i != romover.end() ? i->second : a * 2654435761u ^ 0xA5A5F00Du; }

// the ROM's file name, as the Pocket gives it (256 bytes, zeros after it)
static u32 nameword(u32 k) { static const char n[260] = "/Assets/nds/common/A Game, with a long name (Europe) (Rev 1).nds"; u32 v; memcpy(&v, n + 4 * k, 4); return v; }
struct Cmd { u32 lb, len, n, slot[5]; bool operator==(const Cmd& o) const {
    if (lb != o.lb || len != o.len || n != o.n) return false;
    for (u32 k = 0; k < n && k < 5; k++) if (slot[k] != o.slot[k]) return false;
    return true; } };
struct Side {
    std::vector<u32> mem;
    std::mt19937_64 g;
    int wait = -1, lat = 0, n = 0, left = 0; u32 a = 0;
    bool ready = false, rvalid = false; u32 rdata = 0;
    size_t next = 0; bool cv = false; u32 ca = 0; int words = -1, idle = 0, quiet = 0;   // client
    long exec_at = -1, mark_at = -1; int busy = 0; Cmd cur{}; bool mk = false; u32 mkerr = 0;  // host
    std::vector<Cmd> cmds; unsigned long long bad = 0, misses = 0; bool wait_d = false;
    Side() : mem(1u << 24) { for (u32 x = 0; x < (1u << 24); x++) mem[x] = x * 0x9E3779B1u ^ 0x5BD1E995u; }
    u32 rd(u32 x) { return mem[x & 0xFFFFFF]; }
    long first_at = 0, wordq = 0; u32 wd_n = 0, wd_tot = 0;      // the command's words in flight: next at first_at, one per wordq/1024 clocks
    int kind = 0;                               // --stale: 1 the file's name, 2 the open
    bool failn = false; int slow = 4; unsigned long long dstall = 0;     // --ss
    unsigned long long run = 0, smax = 0, win = 0, w0 = 0, wmax = 0;   // the longest one stall; the worst DS frame's (560,190 clocks)
    void frame(unsigned long long cyc) {
        if (cyc - w0 >= 560190) { if (stall + held - win > wmax) wmax = stall + held - win; win = stall + held; w0 = cyc; }
    }
    unsigned long long held = 0;                                // clocks a read waits before it is taken (the client held)
    unsigned long long stall = 0, fwait = 0, fsum = 0, fmax = 0, fn = 0;
    void step(bool valid, bool write, bool quad, u32 addr, u32 wd, u32 be) {
        ready = false; rvalid = false;
        if (left > 0) {
            if (lat > 0) lat--;
            else { rvalid = true; rdata = rd(a + n); n++; left--; }
        }
        if (valid && left == 0) {
            if (wait < 0) wait = (int)(g() % slow);
            if (wait-- == 0) {
                ready = true; wait = -1;
                if (write) {
                    u32 o = rd(addr);
                    for (int b = 0; b < 4; b++) if (be >> b & 1) o = (o & ~(0xFFu << 8 * b)) | (wd & 0xFFu << 8 * b);
                    mem[addr] = o;
                } else { a = addr; n = 0; left = quad ? 4 : 1; lat = 1 + (int)(g() % 4); }
            }
        }
    }
};
static void field(const VlWide<4>& w, u32& len, u32& off, u32& nb) {
    auto bit = [&](int k) { return (w[k >> 5] >> (k & 31)) & 1u; };
    auto get = [&](int lo, int wd) { u32 v = 0; for (int k = 0; k < wd; k++) v |= bit(lo + k) << k; return v; };
    nb = get(70, 3); off = get(73, 32); len = get(105, 15);
}
static std::vector<unsigned char> slurp(const char* p) {
    std::vector<unsigned char> v; FILE* f = fopen(p, "rb"); if (!f) { perror(p); exit(2); }
    int c; while ((c = fgetc(f)) != EOF) v.push_back((unsigned char)c); fclose(f); return v;
}

int main(int argc, char** argv) {
    int ss = 0; unsigned long long sse = 0, ssl = 0, ss_end = 0, lw_n = 0, lw_c = 0, lw_max = 0, cv0 = 0, cv1 = 0, cv2 = 0, ssf = 0; bool ssload = false; std::mt19937_64 sg;
    FILE* stalls = nullptr; FILE* port = nullptr; FILE* rows = nullptr; size_t rown = 0; long idle = 0, idle_c = 0; unsigned long long pa = 0, pw = 0;
    int hole = 0, hole_n = 0; long hole_w = -1; int gap = 0, fstop = 0, nofail = 0, stale = 0, openfail = 0, st_reads = 0, st_names = 0, st_opens = 0, st_bad = 0, errn = 0, errp = 100; unsigned long long err_c = 0; long fs_at = -1, fs_first = -1, fs_word = -1; size_t fs_n = 0, fs_cmd = 0; unsigned long long bh_n = 0, bh_c = 0, bh_max = 0, bh_at = 0;
    Verilated::commandArgs(argc, argv);
    unsigned long long seed = 1; u32 reads = 3000; const char* fr = nullptr; const char* fn = nullptr; int strict = 0, pace = 0, files = 0, trace = 0, dsrom = 0, link = 0, part = 0, noref = 0; const char* rpl = nullptr; const char* rfn = nullptr; long f0 = 0, f1 = 1 << 30;
    for (int i = 1; i + 1 < argc; i++) {
        std::string s = argv[i];
        if (s == "--seed") seed = atoll(argv[++i]);
        else if (s == "--reads") reads = atoi(argv[++i]);
        else if (s == "--ref") fr = argv[++i];
        else if (s == "--new") fn = argv[++i];
        else if (s == "--strict") strict = atoi(argv[++i]);
        else if (s == "--pace") pace = atoi(argv[++i]);
        else if (s == "--files") files = atoi(argv[++i]);
        else if (s == "--trace") trace = atoi(argv[++i]);
        else if (s == "--noref") noref = atoi(argv[++i]);
        else if (s == "--ss") ss = atoi(argv[++i]);
        else if (s == "--part") part = atoi(argv[++i]);
        else if (s == "--link") link = atoi(argv[++i]);
        else if (s == "--stalls") stalls = fopen(argv[++i], "w");   // the new side's stalled and held clocks, a line every 1,000 clocks
        else if (s == "--port") port = fopen(argv[++i], "w");     // the new side's SDRAM port, a line a ms (33,514 clocks): accesses, words, commands so far, client reads so far
        else if (s == "--rows") rows = fopen(argv[++i], "w");     // --replay: a line a trace row at its first read: the row, the new side's waits so far (stall + held clocks)
        else if (s == "--idle") idle = atol(argv[++i]);           // clocks to go on after the last read
        else if (s == "--replay") rpl = argv[++i];
        else if (s == "--rom") rfn = argv[++i];
        else if (s == "--first") f0 = atol(argv[++i]);
        else if (s == "--last") f1 = atol(argv[++i]);
        else if (s == "--gap") gap = atoi(argv[++i]);             // one read in N is followed by up to 60 ms without one
        else if (s == "--hole") hole = atoi(argv[++i]);           // (--part 1) a failing command lands but for one word, half the time of the group the client waits for (a full FIFO, LINK_FIX without 32), not up to a word
        else if (s == "--errn") errn = atoi(argv[++i]);           // every --errp'th (100) command of the new side starts a run of N that all fail
        else if (s == "--stale") stale = atoi(argv[++i]);         // from this command on the ROM's file fails every read until it is opened again (OPTS 2)
        else if (s == "--openfail") openfail = atoi(argv[++i]);   // and the first N opens fail as well
        else if (s == "--errp") errp = atoi(argv[++i]);
        else if (s == "--nofail") nofail = atoi(argv[++i]);       // no command fails by itself (else one in nine: the first of them that is the background fill's ends it)
        else if (s == "--fstop") fstop = atoi(argv[++i]);         // the background fill's stops, after the last read (--idle): 1 the save states' word, 2 a late marker, 3 an error
        else if (s == "--dsrom") dsrom = atoi(argv[++i]);
    }
    rng.seed(seed); sg.seed(seed * 31 + 9);
    Vtb_scpu_eq* t = new Vtb_scpu_eq;
    Side sn, sr; sn.g.seed(seed * 7 + 1); sr.g.seed(seed * 13 + 5);
    auto load = [](Side& s, const std::vector<unsigned char>& b) {
        for (size_t i = 0; i + 3 < b.size() + 3; i += 4) {
            u32 w = 0; for (int k = 0; k < 4; k++) if (i + k < b.size()) w |= (u32)b[i + k] << 8 * k;
            s.mem[FW_W + (u32)(i / 4)] = w;
        }
    };
    load(sn, slurp(fn)); load(sr, slurp(fr));
    u32 rom = 0x10000 + r(0x200000); if (r(3) == 0) rom &= ~0xFFFu;
    u32 nb = (rom + 0xFFF) >> 12;
    bool ndt = r(4) != 0;
    std::vector<unsigned long long> rt;         // --replay: each quad's time in the trace (its row's first quad; else 0)
    std::vector<u32> rq;
    if (rpl) {
        auto b = slurp(rfn); rom = (u32)b.size(); nb = (rom + 0xFFF) >> 12; ndt = true;
        romfile.resize((rom + 3) / 4); memcpy(romfile.data(), b.data(), rom);
        FILE* f = fopen(rpl, "r"); char l[256]; long fr_, ln_; unsigned long long c, c0 = 0; u32 a, n;
        if (!f || !fgets(l, sizeof l, f)) { perror(rpl); return 2; }
        while (fgets(l, sizeof l, f)) if (sscanf(l, "%ld,%ld,%llu,%u,%u", &fr_, &ln_, &c, &a, &n) == 5 && fr_ >= f0 && fr_ <= f1 && a + n <= rom) {
            if (rt.empty()) c0 = c;
            for (u32 o = 0; o < n; o += 16) { rq.push_back((a + o) & ~15u); rt.push_back(o ? 0 : c - c0 + 1); }
        }
        fclose(f); reads = (u32)rq.size(); if (!reads) { printf("no reads\n"); return 2; }
    }
    // --dsrom: no .ndt, but a DS header (its CRC-16 right) and a FAT of files with byte sizes in the ROM; the new
    // firmware builds the read-ahead fields from them, which must equal the plugin's rule (tools/pocket-plugin
    // src/rom.rs Rom::table), checked at the end
    std::vector<u32> want;
    if (dsrom) {
        ndt = false;
        std::vector<std::pair<u32, u32>> spans;
        spans.push_back({0x4000 + 4 * r(0x400), 0}); spans[0].second = spans[0].first + 4 + 4 * r(0x4000);
        spans.push_back({spans[0].second + 4 * r(64), 0}); spans[1].second = spans[1].first + 4 + 4 * r(0x2000);
        u32 nf = 1 + r(300), fo = (spans[1].second + 0x200 + 3) & ~3u;
        u32 a = fo + 8 * nf;
        std::vector<std::pair<u32, u32>> fat;
        for (u32 k = 0; k < nf; k++) {
            u32 st = a + 4 * r(64), len = r(8) == 0 ? 0 : 1 + r(files ? 4096 * files : 0x8000);
            if (r(40) == 0) st = 0xFFFFFF00u;   // past the ROM's end (its end wraps)
            fat.push_back({st, st + len}); if (st < rom) a = st + len;
        }
        if (r(2)) std::swap(fat[0], fat[nf - 1]);   // out of order: later spans overwrite earlier ones
        for (u32 k = 0; k < nf; k++) { romover[fo + 8 * k] = fat[k].first; romover[fo + 8 * k + 4] = fat[k].second; }
        romover[0x20] = spans[0].first; romover[0x2C] = spans[0].second - spans[0].first;
        romover[0x30] = spans[1].first; romover[0x3C] = spans[1].second - spans[1].first;
        romover[0x48] = fo; romover[0x4C] = 8 * nf;
        for (auto& f : fat) spans.push_back(f);
        u32 c = 0xFFFF;
        for (u32 i = 0; i < 0x15E; i++) { c ^= romword(i & ~3u) >> 8 * (i & 3) & 0xFF; for (int k = 0; k < 8; k++) c = c & 1 ? c >> 1 ^ 0xA001 : c >> 1; }
        romover[0x15C] = (romword(0x15C) & 0xFFFF) | c << 16;
        want.assign(nb, 0); unsigned long long budget = 4ull * nb;
        for (auto& sp : spans) {
            u32 e = sp.second < rom ? sp.second : rom; if (sp.first >= e) continue;
            for (u32 b = (sp.first + 0xFFF) >> 12, se = (e + 0xFFF) >> 12; b < se && budget; b++, budget--) want[b] = std::min(se - 1 - b, 4u);
        }
    }
    for (Side* s : {&sn, &sr}) { s->mem[NDT_W] = ndt ? 0x3154444E : 0x12345678; s->mem[NDT_W + 1] = 1; s->mem[NDT_W + 3] = rom; }
    if (rpl) {
        auto w = [&](u32 a) { return romword(a); };
        u32 fo = w(0x48), fs = w(0x4C); std::vector<std::pair<u32, u32>> sp;
        sp.push_back({w(0x20), w(0x20) + w(0x2C)}); sp.push_back({w(0x30), w(0x30) + w(0x3C)});
        for (u32 k = 0; k < fs / 8; k++) sp.push_back({w(fo + 8 * k), w(fo + 8 * k + 4)});
        for (u32 b = 0; b < nb; b++) sn.mem[TABLE_W + b] = sr.mem[TABLE_W + b] = 0;
        for (auto& q : sp) { u32 e = std::min(q.second, rom); if (q.first >= e) continue;
            for (u32 b = (q.first + 0xFFF) >> 12, se = (e + 0xFFF) >> 12; b < se; b++) sn.mem[TABLE_W + b] = sr.mem[TABLE_W + b] = std::min(se - 1 - b, 4u) << 29; }
    } else if (ndt) {  // NitroFS-like files: runs of blocks, each block's field min(4, blocks left in its file)
        u32 b = 0;
        while (b < nb) {
            u32 len = 1 + r(r(4) == 0 ? 40 : 6); if (files) len = 1 + r(files);
            for (u32 k = 0; k < len && b < nb; k++, b++) {
                u32 left = len - k - 1; if (left > 4) left = 4;
                sn.mem[TABLE_W + b] = sr.mem[TABLE_W + b] = left << 29;
            }
        }
    }
    std::vector<u32> list(reads);
    // interleaved streams (White 2's map archive reads two), each a cursor: blocks stepping 0-2 at a random
    // offset, or (smode) 512 bytes a read, as Pokemon's file reads, with a jump now and then
    u32 ns = 1 + r(3); bool smode = r(2);
    { u32 cur[3] = {r(rom), r(rom), r(rom)}; for (auto& a : list) {
        u32 k = r(ns);
        if (smode) { cur[k] = r(200) ? (cur[k] + 512) % rom : r(rom); a = cur[k] & ~15u; continue; }
        u32 b = r(3) ? ((cur[k] >> 12) + r(3)) % nb : r(nb); cur[k] = b << 12;
        a = (b << 12 | r(4096)) & ~15u; if (a >= rom) a = (rom - 1) & ~15u; } }
    if (rpl) list = rq;
    t->reset = 1; t->start = 0; t->rom_size = rom;
    auto tick = [&]() { t->clk = 0; t->clk_r = 0; t->eval(); t->clk = 1; t->clk_r = !noref; t->eval(); };
    for (int i = 0; i < 4; i++) tick();
    t->reset = 0;
    unsigned long long cyc = 0, limit = (unsigned long long)reads * (60000 + 4ull * pace) + 40000000ull;
    if (ss || link) limit = (unsigned long long)reads * 600000 + 40000000ull;
    if (gap) limit += (unsigned long long)reads / gap * 1100000;
    limit += idle;
    if (rpl) limit = rt.back() + 4000000000ull;
    if (noref) sr.next = list.size();           // (its clock is stopped: --replay only)
    bool restarted = rpl != nullptr; int restart_at = -1; unsigned long long t_go[2] = {0, 0};
    for (; cyc < limit; cyc++) {
        if (cyc == 10) t->start = 1;
        // the restart: when both clients have done half the list and are idle
        if (!restarted && sn.next >= reads / 2 && sr.next >= reads / 2 && !sn.cv && !sr.cv && sn.words < 0 && sr.words < 0
            && sn.mark_at < 0 && sr.mark_at < 0 && sn.exec_at < 0 && sr.exec_at < 0 && (!strict || (sn.quiet > 256 && sr.quiet > 256))) { restarted = true; restart_at = (int)(cyc % 1000000);
            for (Side* s : {&sn, &sr}) { s->left = 0; s->wait = -1; s->lat = 0; }   // the SDRAM port resets with the cache (rst_bus): a read in flight is dropped
            t->reset = 1; t->start = 0; tick(); tick(); t->reset = 0; for (int i = 0; i < 10; i++) tick(); t->start = 1; }
        t->fc_busy_n = sn.busy > 0; t->fc_busy_r = sr.busy > 0;
        t->mk_valid_n = sn.mk; t->mk_err_n = sn.mkerr; t->mk_valid_r = sr.mk; t->mk_err_r = sr.mkerr; sn.mk = sr.mk = false;
        t->c_valid_n = sn.cv; t->c_addr_n = sn.cv || t->c_use_n ? sn.ca : sn.ca ^ 0x15555550u; t->c_valid_r = sr.cv; t->c_addr_r = sr.ca;
        t->m_ready_n = sn.ready; t->m_rvalid_n = sn.rvalid; t->m_rdata_n = sn.rdata;
        t->m_ready_r = sr.ready; t->m_rvalid_r = sr.rvalid; t->m_rdata_r = sr.rdata;
        t->eval();
        auto serve = [&](Side& s, bool c_ready, bool r_valid, u32 r_data, bool ready_c, bool fc_send, const VlWide<4>& fc, bool isnew) {
            // client
            if (s.cv && !c_ready && ready_c) s.held++;
            if (s.cv && c_ready) { s.cv = false; s.words = 0; }
            else if (s.words >= 0 && r_valid) {
                if (s.ca + 4 * s.words < rom && r_data != romword(s.ca + 4 * s.words)) { if (s.bad++ < 5) printf("  %s cycle %llu: read %08x word %d = %08x, ROM %08x\n", isnew ? "new" : "ref", cyc, s.ca, s.words, r_data, romword(s.ca + 4 * s.words)); }
                if (++s.words == 4) { s.words = -1; s.idle = pace + (int)(s.g() % 7);
                    if (gap && isnew && sg() % gap == 0) s.idle = (int)(sg() % 2000000);
                    u32 k = (s.ca >> 12) - s.cur.lb;
                    if (ss && isnew && cyc > ss_end && s.exec_at >= 0 && k < s.cur.n && s.wd_n < std::min(s.wd_tot, (k + 1) * 1024) && sg() % ss == 0 && s.next < list.size()) {
                        long dur = 1 + (long)(sg() % (sg() % 3 == 0 ? 670000 : sg() % 2 ? 100000 : 3000));
                        sse++; ss_end = cyc + dur; s.idle = (int)dur; s.slow = 4 + (int)(sg() % 60); ssload = sg() % 2; ssl += ssload;
                        if (sg() % 2) s.dstall = cyc + sg() % dur;                                      // the drain falls behind
                        if (sg() % 3 == 0) s.first_at += (long)(sg() % (2 * dur));                      // the Pocket pauses
                        if (sg() % 8 == 0) { s.failn = true; s.wd_tot = s.wd_n + 1; ssf++; }            // the command fails here
                        if (ssload) {
                            u32 b = s.ca & ~0xFFFu, q = (u32)sg(), x = b;
                            switch (sg() % 6) {
                            case 0: x = b + (q % ((s.ca & 0xFFFu) + 1)); break;                          // before the last quad
                            case 1: case 2: x = b + (s.ca & 0xFFFu) + q % (4096 - (s.ca & 0xFFFu)); break;   // after it
                            case 3: x = b + 4080; break;                                                // the block's end
                            case 4: x = ((s.cur.lb + q % s.cur.n) << 12) + (q >> 8) % 4096; break;       // the run
                            default: x = q % rom; }
                            list[s.next] = std::min(x, rom - 1) & ~15u;
                        }
                    } }
            } else if (!s.cv && s.words < 0 && ready_c && s.next < list.size() && !(restarted == false && s.next >= reads / 2)) {
                unsigned long long& go = t_go[isnew ? 0 : 1];
                if (rpl && !go) go = cyc;
                if (rpl ? (rt[s.next] == 0 || cyc >= go + rt[s.next] + s.stall + s.held) : s.idle-- <= 0 && (!strict || (s.quiet > 256 && s.exec_at < 0 && s.mark_at < 0 && !s.mk))) { if (rows && isnew && rt[s.next]) fprintf(rows, "%zu %llu\n", rown++, s.stall + s.held); s.ca = list[s.next++]; s.cv = true; if (trace > 1 && isnew) printf("  new %llu read %x\n", cyc, s.ca); }
            }
            // host
            if (isnew) t->d_acc = 0;
            bool one = false;
            if (fc_send) {
                u32 len, off, n; field(fc, len, off, n);
                s.cur.lb = off >> 12; s.cur.len = len; s.cur.n = n;
                for (int k = 0; k < 5; k++) {   // the slots from the MLAB (fc_data has none since 21c8d70e)
                    if (isnew) { t->fc_sel_n = k; t->eval(); s.cur.slot[k] = t->fc_slot_n; }
                    else { t->fc_sel_r = k; t->eval(); s.cur.slot[k] = t->fc_slot_r; }
                }
                s.cmds.push_back(s.cur);
                if (trace) printf("  %s %llu cmd %x+%u\n", isnew ? "new" : "ref", cyc, s.cur.lb, s.cur.n);
                s.busy = 3 + (int)(s.g() % 6); s.wd_n = 0; s.wd_tot = (s.cur.len + 3) / 4;
                if (isnew) hole_w = -1;
                if (part && !rpl && !nofail && s.cmds.size() % 9 == 8) { u32 x = (u32)(s.g() % s.wd_tot); if (!hole) s.wd_tot = 1 + x; else if (isnew) { hole_n++; hole_w = s.ca >> 12 == s.cur.lb && s.cmds.size() % 2 ? (long)(s.ca >> 4 & 255) * 4 + (x & 3) : x; } }     // it fails: the rest never lands
                if (errn && isnew && s.cmds.size() >= (size_t)errp && s.cmds.size() % errp < (size_t)errn) { s.failn = true; s.wd_tot = 1; err_c++; }   // (nothing but the first word lands)
                s.kind = 0;
                if (isnew && stale) {
                    static bool open = false; const bool st = s.cmds.size() >= (size_t)stale && !open;
                    if (s.cur.lb == 0x3C000) { s.kind = 1; s.wd_tot = 64; st_names++; }
                    else if (s.cur.lb == 0x3E000) {
                        s.kind = 2; s.wd_tot = 1; st_opens++;
                        bool ok = !s.mem[0x38000 + 64] && !s.mem[0x38000 + 65];
                        for (u32 k = 0; k < 64; k++) ok = ok && s.mem[0x38000 + k] == nameword(k);
                        if (!ok) { st_bad++; s.failn = true; } else if (openfail > 0) { openfail--; s.failn = true; } else open = true;
                    } else if (st) { s.failn = true; s.wd_tot = 1; st_reads++; }
                }
                if (link) {
                    static const double F[9] = {0, 1.77, 3.04, 3.19, 3.34, 3.50, 3.65, 3.80, 3.95};   // ms to the first word
                    s.first_at = (long)cyc + (long)(F[s.cur.n > 8 ? 8 : s.cur.n] * 33514); s.wordq = 71384;
                } else { s.first_at = (long)cyc + 5 + pace + (long)(s.g() % 100); s.wordq = part ? 1024 + (long)(s.g() % 4096) : pace ? pace : 256 + (long)(s.g() % 2048); }
                s.exec_at = s.first_at;
                if (isnew && fstop && idle_c > idle / 4) {
                    if (fs_at < 0 && fstop > 1) { fs_at = (long)cyc; fs_cmd = s.cmds.size(); if (fstop == 2) s.first_at += 2300000; else s.failn = true; }
                    else if (fs_at >= 0) { fs_n++; if (fs_first < 0) fs_first = (long)cyc; }
                }
                if (s.fwait) { unsigned long long d = cyc - s.fwait; s.fsum += d; s.fn++; if (d > s.fmax) s.fmax = d; s.fwait = 0; }
            }
            while (!one && cyc >= s.dstall && s.exec_at >= 0 && (long)cyc >= s.first_at + (long)((long long)s.wd_n * s.wordq / 1024)) {
                u32 w = s.wd_n++; one = ss != 0;        // (the drain: a word a clock at most)
                auto put = [&](u32 v) { if (v < s.wd_tot && !(isnew && (long)v == hole_w) && v >> 10 < s.cur.n && v >> 10 < 5) { if (s.kind != 2) s.mem[CACHE_W + s.cur.slot[v >> 10] * 1024 + (v & 1023)] = s.kind ? nameword(v) : romword((s.cur.lb << 12) + 4 * v); } };
                if (part && isnew && (long)w == hole_w) { if (w >= 3) put(w - 3); if (w + 1 >= s.wd_tot) for (u32 v = w < 3 ? 0 : w - 2; v <= w; v++) put(v); }
                else if (part && isnew) {       // the drain's port has a word accepted up to three before it is in SDRAM
                    t->d_acc = 1; t->d_addr = CACHE_W + s.cur.slot[w >> 10 & 7] * 1024 + (w & 1023);
                    if (w >= 3) put(w - 3);
                    if (w + 1 >= s.wd_tot) for (u32 v = w < 3 ? 0 : w - 2; v <= w; v++) put(v);
                } else put(w);
                if (s.wd_n >= s.wd_tot) { s.exec_at = -1; s.mark_at = (long)cyc + 1 + (link ? 13400 : (long)(s.g() % 400)); }
            }
            if (s.mark_at >= 0 && (long)cyc == s.mark_at) {
                s.mk = true; s.mkerr = s.failn || (!rpl && !nofail && s.cmds.size() % 9 == 8) ? 1 : 0; s.failn = false; s.mark_at = -1;
            }
            if (s.busy > 0) s.busy--;
            // (a load: the state's words, 0x100000 on, in the clocks the block's leave free)
            if (isnew && ss && cyc < ss_end && ssload && !t->d_acc && sg() % 5 == 0) { t->d_acc = 1; t->d_addr = 0x100000 | (u32)(sg() & 0xFFFFF); }
            if (isnew && ss && cyc == ss_end) s.slow = 4;
        };
        { static bool rn = false, rr = false;
          if (t->ready_n && !rn) printf("  new ready at cycle %llu\n", cyc);
          if (t->ready_r && !rr) printf("  ref ready at cycle %llu\n", cyc);
          rn = t->ready_n; rr = t->ready_r; }
        if (t->dg_wait_n && !sn.wait_d) { sn.misses++; if (trace) printf("  new %llu miss %x\n", cyc, sn.ca >> 12); }
        if (t->dg_wait_r && !sr.wait_d) { sr.misses++; if (trace) printf("  ref %llu miss %x\n", cyc, sr.ca >> 12); }
        if (t->dg_wait_n) { if (!sn.wait_d && sn.exec_at < 0 && sn.mark_at < 0) sn.fwait = cyc; sn.stall++; } else sn.fwait = 0;
        if (t->dg_wait_r) { if (!sr.wait_d && sr.exec_at < 0 && sr.mark_at < 0) sr.fwait = cyc; sr.stall++; } else sr.fwait = 0;
        for (Side* s : {&sn, &sr}) { bool w = s == &sn ? t->dg_wait_n : t->dg_wait_r; s->run = w ? s->run + 1 : 0; if (s->run > s->smax) s->smax = s->run; s->frame(cyc); }
        if (fstop == 1 && fs_at < 0 && idle_c > idle / 4) { fs_at = (long)cyc; sn.mem[0x100008] = 1; }
        if (fstop == 1 && fs_at >= 0 && fs_word < 0 && !sn.mem[0x100008]) fs_word = (long)cyc;
        // a miss behind a command that does not bring its block: how long that command holds it up
        if (t->dg_wait_n && !sn.wait_d) { u32 b = sn.ca >> 12; bh_at = (sn.exec_at >= 0 || sn.mark_at >= 0) && b - sn.cur.lb >= sn.cur.n ? cyc : 0; }
        if (bh_at && sn.exec_at < 0 && sn.mark_at < 0) { unsigned long long d = cyc - bh_at; bh_n++; bh_c += d; if (d > bh_max) bh_max = d; bh_at = 0; }
        if (stalls && cyc % 1000 == 999) { static unsigned long long l = 0; fprintf(stalls, "%llu\n", sn.stall + sn.held - l); l = sn.stall + sn.held; }
        { static bool ld = false; static unsigned long long l0 = 0; bool l = t->cov >> 3 & 1; if (l) lw_c++; if (l && !ld) { lw_n++; l0 = cyc; } if (!l && ld && cyc - l0 > lw_max) lw_max = cyc - l0; ld = l; }
        cv0 += t->cov >> 2 & 1; cv1 += t->cov >> 1 & 1; cv2 += t->cov & 1;
        sn.wait_d = t->dg_wait_n; sr.wait_d = t->dg_wait_r;
        serve(sn, t->c_ready_n, t->r_valid_n, t->r_data_n, t->ready_n, t->fc_send_n, t->fc_data_n, true);
        serve(sr, t->c_ready_r, t->r_valid_r, t->r_data_r, t->ready_r, t->fc_send_r, t->fc_data_r, false);
        if (t->m_valid_n && t->m_ready_n) { pa++; pw += t->m_quad_n ? 4 : 1; }
        if (port && cyc % 33514 == 33513) { fprintf(port, "%llu %llu %zu %zu\n", pa, pw, sn.cmds.size(), (size_t)sn.next); pa = pw = 0; }
        sn.quiet = t->m_valid_n ? 0 : sn.quiet + 1; sr.quiet = t->m_valid_r ? 0 : sr.quiet + 1;
        sn.step(t->m_valid_n, t->m_write_n, t->m_quad_n, t->m_addr_n, t->m_wdata_n, t->m_be_n);
        sr.step(t->m_valid_r, t->m_write_r, t->m_quad_r, t->m_addr_r, t->m_wdata_r, t->m_be_r);
        t->clk = 0; t->clk_r = 0; t->eval(); t->clk = 1; t->clk_r = !noref; t->eval();
        if (restarted && sn.next == list.size() && sr.next == list.size() && !sn.cv && !sr.cv && sn.words < 0 && sr.words < 0
            && (idle || (sn.mark_at < 0 && sr.mark_at < 0 && sn.exec_at < 0 && sr.exec_at < 0)) && idle_c++ >= idle) break;
    }
    size_t first = 0, nc = std::min(sn.cmds.size(), sr.cmds.size());
    while (first < nc && sn.cmds[first] == sr.cmds[first]) first++;
    bool done = cyc < limit, same = !strict || (first == nc && sn.cmds.size() == sr.cmds.size());
    if (strict && !same && first < nc) {
        const Cmd& a = sn.cmds[first]; const Cmd& b = sr.cmds[first];
        printf("  command %zu: new lb %u len %u n %u slot0 %u, ref lb %u len %u n %u slot0 %u\n", first, a.lb, a.len, a.n, a.slot[0], b.lb, b.len, b.n, b.slot[0]);
    }
    u32 tbad = 0;
    for (u32 b = 0; b < want.size(); b++) if ((sn.rd(TABLE_W + b) >> 29) != want[b]) { if (tbad++ < 5) printf("  new table block %u: read-ahead %u, rule %u\n", b, sn.rd(TABLE_W + b) >> 29, want[b]); }
    if (dsrom) printf("  read-ahead fields: %u of %u blocks differ from the rule\n", tbad, (u32)want.size());
    if (rpl) for (Side* s : {&sn, &sr}) printf("  %s: stall %.1f ms, held %.1f ms, longest %.1f ms, worst frame %.1f ms, misses %llu, commands %zu; miss to command (link idle) mean %.0f max %llu clk\n", s == &sn ? "new" : "ref", s->stall / 33514.0, s->held / 33514.0, s->smax / 33514.0, s->wmax / 33514.0, s->misses, s->cmds.size(), s->fn ? (double)s->fsum / s->fn : 0.0, s->fmax);
    else printf("  stall new %llu ref %llu clk\n", sn.stall, sr.stall);
    if (stale) printf("  the file stale: %d reads failed, %d names, %d opens, %d with a wrong name\n", st_reads, st_names, st_opens, st_bad);
    if (hole) printf("  commands with one word missing: %d\n", hole_n);
    if (errn) printf("  commands failed on purpose: %llu\n", err_c);
    if (ss) printf("  save states: %llu with a half-landed block, %llu of them loads, %llu failed commands; clocks: block landing under the client %llu, client waiting for its quad %llu, SERV's accesses then %llu\n", sse, ssl, ssf, cv0, cv1, cv2);
    printf("  behind another command: %llu misses, %.1f ms in all, longest %.1f ms; mean wait of a miss %.2f ms\n", bh_n, bh_c / 33514.0, bh_max / 33514.0, sn.misses ? sn.stall / 33514.0 / sn.misses : 0.0);
    printf("  waited for a quad that was there (its command had ended): %llu times, %.2f ms in all, longest %.2f ms\n", lw_n, lw_c / 33514.0, lw_max / 33514.0);
    if (fstop) printf("  stop %d at %ld (command %zu of %zu): %zu commands after it, the first %.0f clocks later; the word cleared after %.0f\n", fstop, fs_at, fs_cmd, sn.cmds.size(), fs_n, fs_first < 0 ? -1.0 : (double)(fs_first - fs_at), fs_word < 0 ? -1.0 : (double)(fs_word - fs_at));
    bool ok = done && same && !lw_n && !sn.bad && !sr.bad && !tbad;
    printf("%s: %s %llu cycles, seed %llu, rom %u bytes, ndt %d, streams %u%s; %zu/%zu commands, %zu same, bad words %llu/%llu; reads %zu/%zu, misses %llu/%llu, ready %d/%d\n",
           ok ? "PASS" : "FAIL", strict ? "strict" : "race", cyc, seed, rom, ndt, ns, smode ? " x512" : "", sn.cmds.size(), sr.cmds.size(), first, sn.bad, sr.bad, sn.next, sr.next, sn.misses, sr.misses, (int)t->ready_n, (int)t->ready_r);
    return ok ? 0 : 1;
}
