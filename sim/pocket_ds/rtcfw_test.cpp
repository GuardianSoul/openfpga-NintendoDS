// nds_rtc_fw with sw/scpu/rtc.h against nds_rtc (the chip all in logic, DS-checked): the firmware runs as a context of its
// own, a random number of clocks between its port accesses, against a game's random transfers: dates and times
// (valid and not, near carries), both hour modes, the reset command, the alarms and the other registers, reads of every
// register. The reference gets its seconds when the firmware publishes them. Reads right after a write (the firmware
// has not seen it yet) are compared only where the byte written was valid, without the hour's PM bit.
#include "Vnds_rtc_fw.h"
#include "Vnds_rtc_fw___024root.h"
#include "Vnds_rtc.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <ucontext.h>
typedef unsigned int u32;
#define BANK d->rootp->nds_rtc_fw__DOT__bank
#define DIRTY d->rootp->nds_rtc_fw__DOT__fw_dirty
static Vnds_rtc_fw *d; static Vnds_rtc *o;
static ucontext_t cg, cf; static char stk[65536];
static unsigned long long n; static int run;            // clocks the game's side may go on for
static unsigned rnd(unsigned k) { return (unsigned)(rand() % k); }
static void eval() { d->clk = o->clk = 0; d->eval(); o->eval(); d->clk = o->clk = 1; d->eval(); o->eval(); n++; }
static void step() { eval(); if (--run <= 0) swapcontext(&cg, &cf); }
static void fgo(int k) { run = k; swapcontext(&cf, &cg); }
static u32 due_n, secs; static bool late;          // (late: that transfer began in the flip's own clocks: the reference holds the second back)
static void op(u32 v) {                                 // a strobe of two clocks; the reference's seconds at the flip
    unsigned b = BANK; d->fw_we = 1; d->fw_d = v; fgo(1); bool at = d->io_req; fgo(1); at |= d->io_req; d->fw_we = 0;
    if (BANK != b && due_n) { late = at; unsigned rq_ = d->io_req; d->io_req = o->io_req = 0; secs += due_n; for (u32 k = 0; k < due_n * 100; k++) { o->tick = 1; eval(); } o->tick = 0; for (int k = 0; k < 20; k++) eval(); due_n = 0; d->io_req = o->io_req = rq_; }
    fgo(20 + rnd(60));
}
static u32 rr() { fgo(10 + rnd(60)); return d->fw_r; }
#define RTC_OP(v) op(v)
#define RTC_R() rr()
#define RTC_SEC_CLKS (3 * 560190u)                      // a second every third frame
#include "../../sw/scpu/rtc.h"
static bool settled;
static void fw() {
    rtc_init();
    for (;;) {
        due_n = rt_due + (rt_acc + FRAME_CLKS >= RTC_SEC_CLKS);
        settled = false; rtc_step();
        settled = !rt_rd && !DIRTY;
        fgo(2000 + rnd(3000));                          // the next frame
    }
}
static void w(unsigned v) { d->io_req = o->io_req = 1; d->io_we = o->io_we = 1; d->io_be = o->io_be = 1; d->io_wdata = o->io_wdata = v; step();
    d->io_req = o->io_req = 0; d->io_we = o->io_we = 0; for (int i = 0; i < 4; i++) step(); }
enum { CS = 4, SCK = 2, SO = 16 };
static void begin() { w(SCK); w(CS | SCK); }
static void end() { w(SCK); }
static void send(unsigned b) { for (int i = 0; i < 8; i++) { unsigned v = (b >> i) & 1; w(CS | SO | v); w(CS | SCK | SO | v); } }
static void recv(unsigned &a, unsigned &b) { a = b = 0; for (int i = 0; i < 8; i++) { w(CS); a |= (d->io_rdata & 1) << i; b |= (o->io_rdata & 1) << i; w(CS | SCK); } }
static unsigned bcd(unsigned v) { return ((v / 10) << 4) | (v % 10); }
static unsigned lw[7];
static void settle() { do step(); while (!settled || DIRTY); }
int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv); d = new Vnds_rtc_fw; o = new Vnds_rtc;
    unsigned seed = argc > 1 ? atoi(argv[1]) : 1, ops = argc > 2 ? atoi(argv[2]) : 20000; srand(seed);
    d->rst = o->rst = 1; for (int i = 0; i < 4; i++) eval(); d->rst = o->rst = 0; for (int i = 0; i < 24; i++) eval();
    getcontext(&cf); cf.uc_stack.ss_sp = stk; cf.uc_stack.ss_size = sizeof stk; cf.uc_link = nullptr; makecontext(&cf, fw, 0);
    swapcontext(&cg, &cf);
    settle();
    begin(); send(0x86); unsigned a, b; recv(a, b); end();   // (the power-on bit, gone after one read: not modelled)
    static const int dim[13] = {0, 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    unsigned wr = 0, rd = 0, fast = 0, bad = 0; bool m24 = true, raw = false, after = false;
    for (unsigned i = 0; i < ops && bad < 8; i++) {
        unsigned k = rnd(16); if (k < 6) late = false;
        auto hour = [&](unsigned h) { return m24 ? bcd(h) : bcd(h % 12) | (h >= 12 ? 0x40 : 0); };
        if (k < 3) {                                        // date and time
            unsigned y = rnd(100), m = 1 + rnd(12), dm = dim[m] + (m == 2 && y % 4 == 0), dd = rnd(3) ? dm - rnd(2) : 1 + rnd(dm);
            unsigned v[7] = {bcd(y), bcd(m), bcd(dd), rnd(7), hour(rnd(2) ? 23 : rnd(24)), bcd(rnd(2) ? 59 : rnd(60)), bcd(rnd(2) ? 55 + rnd(5) : rnd(60))};
            bool inv = rnd(3) == 0; if (inv) v[rnd(7)] = rnd(256);
            bool eq = false; for (int q = 0; q < 7; q++) eq |= v[q] == rt_pub[q];
            if (after && eq) settle();                      // (a reset and, within a frame, a byte the clock showed before it: lost)
            after &= !(settled && !DIRTY);
            begin(); send(0x26); for (unsigned x : v) send(x); end(); wr++; raw |= inv; for (int q = 0; q < 7; q++) lw[q] = v[q];
        } else if (k == 3) { unsigned v[3] = {hour(rnd(24)), bcd(rnd(60)), bcd(rnd(60))}; bool inv = rnd(3) == 0; if (inv) v[rnd(3)] = rnd(256);
            if (after) settle();
            after = false;
            begin(); send(0x66); for (unsigned x : v) send(x); end(); wr++; raw |= inv; }
        else if (k == 4) { settle(); m24 = rnd(3); bool rst = rnd(6) == 0; begin(); send(0x06); send(m24 << 1 | rnd(4) << 2 | rnd(16) << 4 | rst); end(); wr++; raw = true; if (rst && rnd(2)) settle(); else after = rst; }
        else if (k == 5) { static const unsigned rc[] = {0x46, 0x36, 0x76, 0x16, 0x56}; unsigned c = rnd(5); settle(); begin(); send(rc[c]); for (unsigned x = c < 3 ? 1 : 3; x; x--) send(rnd(256)); end(); wr++; settle(); }
        else {
            static const unsigned rc[] = {0xA6, 0xE6, 0xA6, 0xE6, 0x86, 0xC6, 0x96, 0xD6, 0xB6, 0xF6};
            unsigned c = rnd(10);
            if (raw || rnd(2)) settle(); else fast++;
            bool s = settled && !DIRTY; raw = false;
            begin(); send(rc[c]);
            for (unsigned p = 0; p < 8; p++) { recv(a, b);
                unsigned mk = !s && ((c < 4 && rc[c] == 0xA6 && p == 4) || (c < 4 && rc[c] == 0xE6 && p == 0)) ? 0xBF : 0xFF;
                if (((a ^ b) & mk) && !late) { if (bad++ < 8) printf("DIFF op %u: register %02x byte %u: %02x, reference %02x%s\n", i, rc[c], p, a, b, s ? "" : " (right after a write)"); if (c < 4) { printf("   last date written:"); for (unsigned q : lw) printf(" %02x", q); printf("\n"); } } }
            end(); late = false; rd++;
        }
        for (unsigned x = rnd(3) ? rnd(200) : rnd(9000); x; x--) step();
    }
    printf("RTCFW %s seed %u: %u writes, %u reads (%u without waiting), %u seconds, %llu clocks\n", bad ? "FAIL" : "PASS", seed, wr, rd, fast, secs, n);
    return bad != 0;
}
