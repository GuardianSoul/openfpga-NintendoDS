/* SPDX-License-Identifier: MIT
 * The ROM cache's policy on SERV (rtl/pocket/nds_cart_scpu.sv): the same
 * steps as nds_cart_cache.sv's state machine (its header documents the
 * layout and the strategy), in the same order, so that the same client
 * reads give the same APF commands, slots and table.
 */
typedef unsigned int u32;

#define TABLE_W 0x300000u
#define OWNER_W 0x340000u
#define NDT_W   (TABLE_W - 0x400u)
#define CACHE_W 0x400000u
#define PREFETCH 1
/* blocks fetched past the one asked for, in a demand run and in a prefetch run (at most the table's
 * read-ahead field, up to 4). 0 (2026-11-06, docs/memory-replay.md "Read-ahead of one block"): on the
 * Pocket's link (0.9 ms a command + 2.3 ms a block) unread read-ahead blocks the next demand miss;
 * White 2's event start at the Route 19 gate waited 72 ms in one frame with 4, 28 ms with 0, and every
 * census trace stalls less */
#define AHEAD 0
/* a prefetch run's blocks past its first: 0 after a demand miss that starts a stream; each time the client reaches
 * the stream's prefetched run, or outruns it, the next run takes 2 x + 1, up to PF_MAX. Random reads keep one-block
 * prefetches; a stream gets ahead of the client (docs/memory-replay.md, "Prefetch ramp"). 1 (runs of 1, then 2
 * blocks) with streams: on the Pocket's link (the maintainer's NDSPlay19 log: 4.2-4.6 ms a block) a demand miss behind a
 * 5-block run waited too long; every census trace stalls less with 2 (docs/memory-replay.md, "Streams") */
#define PF_MAX 1
/* streams, each with its own prefetch (docs/memory-replay.md, "Streams"): White 2 reads its map archive as two
 * interleaved sequential streams; with one prefetch each stream's miss replaced the other's prefetch. A demand
 * miss on a stream's next block continues it, any other starts one in the least recently used entry; the
 * cache's new-block event (write 5 bit 29) tells when the client enters a stream's last prefetched run */
#define NS 4
#define NONE 0xFFFFFFFFu

#define IO(r)   (*(volatile u32 *)(0x80000000u + 4u * (r)))
#define SD(w)   (*(volatile u32 *)(0x40000000u + 4u * (w)))
#define SD8(w)  ((volatile unsigned char *)(0x40000000u + 4u * (w)))

/* status (read 0 / 3) */
#define S_MISS   (1u << 31)
#define S_SEEN   (1u << 30)
#define S_MK     (1u << 29)
#define S_MKERR  (1u << 28)
#define S_BUSY   (1u << 27)
#define S_REF    (1u << 26)
#define S_LASTV  (1u << 25)
/* control (write 6) */
#define C_READY  1u
#define C_FAIL   2u
#define C_MISS   4u
#define C_LAST   8u
#define C_SEEN   16u
#define C_GO     64u      /* release the held client */
#define C_DUE    128u     /* a prefetch is due */
#define C_UNDUE  256u
#define C_LANDED 512u     /* the background prefetch is finished */
#define S_HOLD   (1u << 24)
#define S_DUE    (1u << 23)
#define S_CPEND  (1u << 21)   /* a controls frame waits (read 4 takes it) */
#define S_CPEN   (1u << 20)   /* at that frame: the pen was down */

static u32 rom_size, nblocks, hand, wrapped, SLOTS, scanning;
/* the run */
static u32 lb, run_n, run_ra[5], run_slot[5];
/* the prefetch in flight (one at a time) */
static u32 pf_fly, pf_lb, pf_k;
/* streams: the next block to fetch (NONE: the file ends), the first block of the last prefetched run (NONE: not
 * watched), the next run's blocks past its first, a prefetch due, last use */
static u32 s_next[NS], s_trig[NS], s_ahead[NS], s_due[NS], s_used[NS], now;

static void ctl_poll(u32 st);     /* the controls' step while waiting (below) */

static u32 ref_get(u32 s) { IO(4) = s; return IO(0) & S_REF; }
static void ref_set(u32 s, u32 v) { IO(4) = s | v << 16 | 1u << 17; }

static u32 min_ra(u32 ra, u32 after) { return ra > after ? after & 7u : ra; }

/* allocate the run's slots (CLOCK), evicting their old blocks. In the hand's first round no slot has
 * an owner and no reference bit counts (nothing clears them: stale after a reset, garbage in SDRAM) */
static void alloc(void)
{
    for (u32 k = 0; k < run_n; k++) {
        for (;;) {
            u32 h = hand;
            hand = hand == SLOTS - 1 ? 0 : hand + 1;
            /* a pair of slots has one bit: looked at on the even slot; the odd one then goes too */
            if (wrapped && !(h & 1) && ref_get(h)) { ref_set(h, 0); hand = h + 2 == SLOTS ? 0 : h + 2; continue; }
            run_slot[k] = h;
            ref_set(h, 1);
            u32 o = wrapped ? SD(OWNER_W + h) : 0;
            if (o >> 31) {
                u32 b = o & 0x3FFFFu;
                volatile unsigned char *t = SD8(TABLE_W + b);   /* byte enables 0111: the read-ahead field stays */
                t[0] = 0; t[1] = 0; t[2] = 0;
                if ((IO(0) & S_LASTV) && (IO(2) & 0x3FFFFu) == b) IO(6) = C_LAST;
            }
            SD(OWNER_W + h) = 1u << 31 | (lb + k);
            if (hand == 0) wrapped = 1;
            break;
        }
    }
}

static void send(u32 len, u32 bg)
{
    while (IO(0) & S_BUSY) ;
    for (u32 k = 0; k < run_n; k++) IO(8 + k) = run_slot[k];
    IO(2) = run_n | lb << 3;
    IO(3) = len | 1u << 31 | bg << 30;
}

static void mark_valid(void)
{
    for (u32 k = 0; k < run_n; k++)
        SD(TABLE_W + lb + k) = run_ra[k] << 29 | 1u << 16 | (run_slot[k] & 0x3FFFu);
}

static u32 run_cont(void)
{
    return run_ra[run_n - 1] != 0 && lb + run_n < nblocks;
}

/* fetch block b's run (b not cached), cap blocks past b; pfm: a background prefetch. Returns whether the file goes
 * on past the run */
static u32 fetch(u32 b, u32 pfm, u32 cap)
{
    lb = b;
    u32 q = SD(TABLE_W + lb);
    u32 after = nblocks - 1 - lb;
    run_ra[0] = q >> 29; run_n = 1;
    u32 ext = min_ra(q >> 29, after);
    if (ext > cap) ext = cap;
    if (ext != 0) {
        for (;;) {
            q = SD(TABLE_W + lb + run_n);
            if (q & 1u << 16) break;
            run_ra[run_n] = q >> 29;
            if (run_n++ == ext) break;
        }
    }
    alloc();
    u32 end = lb + run_n;
    u32 len = end == nblocks && (rom_size & 0xFFFu) ? ((run_n - 1) << 12) + (rom_size & 0xFFFu) : run_n << 12;
    if (pfm) {
        send(len, 1);
        pf_fly = 1; pf_lb = lb;
        return run_cont();
    }
    for (u32 tries = 0;; tries++) {
        send(len, 0);
        u32 st;
        while (!((st = IO(0)) & S_MK)) ctl_poll(st);
        if (!(st & S_MKERR)) break;
        if (tries == 3) { IO(6) = C_FAIL; break; }
    }
    mark_valid();
    return run_cont();
}

static u32 ramp(u32 a) { return a * 2 + 1 > PF_MAX ? PF_MAX : a * 2 + 1; }

static void due(u32 k)
{
    if (s_next[k] == NONE) return;
    s_due[k] = 1;
    IO(6) = C_DUE;
}

/* the first due stream's next run, in the background (the client is held). Blocks already cached are looked
 * past (up to 8): the run starts at the first that is not */
static void prefetch(void)
{
    for (u32 k = 0; k < NS; k++) {
        if (!s_due[k]) continue;
        s_due[k] = 0;
        u32 b = s_next[k], q;
        for (u32 i = 0; (q = SD(TABLE_W + b)) & 1u << 16; i++) {
            if (!(q >> 29) || b + 1 >= nblocks) { b = NONE; break; }   /* the file ends */
            if (i == 7) break;
            b++;
        }
        if (b == NONE) { s_next[k] = NONE; s_trig[k] = NONE; continue; }
        if (q & 1u << 16) { s_trig[k] = b; s_next[k] = b + 1; continue; }   /* still cached: the client reaching it goes on */
        u32 c = fetch(b, 1, s_ahead[k]);
        pf_k = k; s_trig[k] = b;
        s_next[k] = c ? b + run_n : NONE;
        break;
    }
    for (u32 k = 0; k < NS; k++) if (s_due[k]) { IO(6) = C_DUE; break; }
}

/* the controls' per-frame work (rtl/pocket/nds_controls.sv FW = 1, whose header has the registers; docs/space-ctl.md):
 * the left stick's D-pad, the cursor and its idle count, the gestures, the touch points and their setup. It runs in
 * steps (c_ph) between the cache's work: the main loop runs a step only while no miss, held client or new-block event
 * waits, and the waits for a command's marker or the host run them too, so a miss waits for one step at most */
static u32 c_ph, c_r, c_set, c_jp, c_x, c_y, c_idle, c_tq, c_fbq, c_act, c_kind, c_btn, c_step, c_w1, c_tog;
/* Touch points (Core Setting "Touch: Mark Points", an action; docs/touch-gestures.md): where a button's Touch or
 * gesture starts; a button without one starts at the cursor. The action starts setup: it asks in turn for every button
 * that does something in touch mode (c_walk: those still to come), the cursor in that button's colour. The button
 * places its point at the cursor, START leaves it without one, and a button not asked for yet keeps the point it had.
 * The points are data slot 9 (core_top_ds PTS): the Pocket loads them from the SD card at launch and writes them back
 * on quit */
#define PTS_W    0x140000u
#define PTS_ID   0x31505444u  /* "DTP1" */
#define PT_NONE  0xFFFFu      /* (y 255: no point) */
static u32 c_pt[4], c_run, c_walk, c_start, c_age, c_end;  /* (c_run 4: setup's picture is on screen, its buffer free) */
#define K_TOUCH  1            /* the menu's codes: 0 None, 1 Touch, 2 Circle, 3 Big Circle, 4-7 Swipe Up Left Down Right, 8 Rub */
#define K_RUB    8
#define W_START  (1u << 14)
#define W_STOP   (1u << 15)
#define W_CARD   (1u << 13)
static void pt_load(void)
{
    u32 a = SD(PTS_W + 1), b = SD(PTS_W + 2), ok = SD(PTS_W) == PTS_ID && SD(PTS_W + 3) == (PTS_ID ^ a ^ b);
    if (!ok) a = b = 0xFFFFFFFFu;
    c_pt[0] = a & 0xFFFFu; c_pt[1] = a >> 16; c_pt[2] = b & 0xFFFFu; c_pt[3] = b >> 16;
}
static void pt_save(void)
{
    u32 a = c_pt[0] | c_pt[1] << 16, b = c_pt[2] | c_pt[3] << 16;
    SD(PTS_W) = PTS_ID; SD(PTS_W + 1) = a; SD(PTS_W + 2) = b; SD(PTS_W + 3) = PTS_ID ^ a ^ b;
}
/* the lowest button of a mask (not 0) */
static u32 c_low(u32 m) { u32 b = 0; while (!(m & 1)) { m >>= 1; b++; } return b; }
/* a gesture point's offset, a sixteenth of a turn apart: Circle 2 round(12 sin), Big Circle round(48 sin) */
static const signed char c_sin[32] = { 0, 10, 16, 22, 24, 22, 16, 10, 0, -10, -16, -22, -24, -22, -16, -10,
                                       0, 18, 34, 44, 48, 44, 34, 18, 0, -18, -34, -44, -48, -44, -34, -18 };
/* the right stick's pixels a frame beyond the dead zone of 32 ((deflection - 32) / 8), signed; v: value / 8 */
static inline __attribute__((always_inline)) int c_rate(u32 v)
{
    u32 m = (v & 16 ? v : ~v) & 15;
    int d = m > 4 ? (int)m - 4 : 0;
    return v & 16 ? d : -d;
}
/* c + d clamped to 0..hi */
static u32 c_add(u32 c, int d, int hi)
{
    int v = (int)c + d;
    return v < 0 ? 0 : v > hi ? (u32)hi : (u32)v;
}
/* setup's picture: nds_video lays it over the whole screen (256 x 192 in RGB565 at MARK_W, the bottom screen's buffer,
 * free while setup shows that screen live), clear where green's low bit is 0. In it: the help card, a line of text in
 * the middle of the edge away from the cursor ("A: Mark   START: Skip", the letter in its button's colour), and every
 * point marked so far, its button's letter on a black square. A step clears 32 words or draws one column (9 rows: 7 of
 * the font and a margin), so a miss never waits long */
#define MARK_W   0x380000u
#define MARK_N   (192u * 128u)
#define M_BLACK  0x0020u
static u32 c_card, c_bot;               /* the button on the card (4: no card), its edge (1: bottom) */
static u32 c_mw, c_me, c_mc, c_on;      /* the words to clear, then the column to draw (M_DONE: all done); it may show */
#define M_CARD   128u                   /* columns: the card's, then nine a point */
#define M_DONE   (M_CARD + 36u)
static const unsigned char font[][5] = {   /* 5 x 7, a byte a column, bit 0 the top */
    { 0x7E, 0x11, 0x11, 0x11, 0x7E }, { 0x7F, 0x49, 0x49, 0x49, 0x36 }, { 0x63, 0x14, 0x08, 0x14, 0x63 }, { 0x07, 0x08, 0x70, 0x08, 0x07 }, /* A B X Y */
    { 0, 0, 0, 0, 0 }, { 0, 0x36, 0x36, 0, 0 }, { 0x46, 0x49, 0x49, 0x49, 0x31 }, { 0x01, 0x01, 0x7F, 0x01, 0x01 },   /* 4: space : S T */
    { 0x7F, 0x09, 0x19, 0x29, 0x46 }, { 0x7F, 0x02, 0x0C, 0x02, 0x7F }, { 0x20, 0x54, 0x54, 0x54, 0x78 }, { 0x7C, 0x08, 0x04, 0x04, 0x08 }, /* 8: R M a r */
    { 0x7F, 0x10, 0x28, 0x44, 0 }, { 0, 0x44, 0x7D, 0x40, 0 }, { 0x7C, 0x14, 0x14, 0x14, 0x08 } };                    /* 12: k i p */
static const unsigned char card_s[21] =
    { 4, 5, 4, 9, 10, 11, 12, 4, 4, 4, 6, 7, 0, 8, 7, 5, 4, 6, 12, 13, 14 };                /* (the button:) Mark   START: Skip */
static const u32 card_c[4] = { 0xF820u, 0xFFE0u, 0x053Fu, 0x07E0u };     /* A red, B yellow, X blue, Y green */
static void mark_col(u32 x, u32 y, u32 bits, u32 col)
{
    volatile unsigned short *p = (volatile unsigned short *)&SD(MARK_W) + (y << 8) + x;
    if (x < 256) for (u32 r = 0; r < 9; r++, p += 256, bits >>= 1) if (y + r < 192) *p = bits & 2 ? col : M_BLACK;
}
static void mark_step(void)
{
    static u32 ch, cc;                              /* the card's character or the point's button, and its column there */
    u32 n = c_mc;
    if (c_mw < c_me) {                              /* (unrolled: the loop's own instructions cost as much as a store) */
        volatile u32 *p = &SD(MARK_W + c_mw), *e = p + 32;
        do { p[0] = 0; p[1] = 0; p[2] = 0; p[3] = 0; p[4] = 0; p[5] = 0; p[6] = 0; p[7] = 0; p += 8; } while (p != e);
        c_mw += 32; return;
    }
    if (n < M_CARD) {
        u32 bits = 0, col = 0xFFFFu;
        if (c_card == 4) { c_mc = M_CARD; ch = 0; cc = 0; return; }
        if (n < 2) { ch = 0; cc = 0; }              /* (a margin of two; one is left on the right) */
        else {
            u32 g = card_s[ch];
            if (!ch) { g = c_card; col = card_c[g]; }
            if (cc < 5) bits = font[g][cc];
            if (++cc == 6) { cc = 0; ch++; }
        }
        mark_col(64 + n, c_bot ? 183 : 0, bits << 1, col);
        if (n == M_CARD - 1) { ch = 0; cc = 0; }
    } else {
        u32 b = ch, k = cc, p = c_pt[b];
        if (++cc == 9) { cc = 0; ch++; }
        if (p != PT_NONE)                           /* (setup starts without points: these are this one's) */
            mark_col((p & 0xFFu) + k - 4, (p >> 8) - 4, k - 2 < 5 ? (u32)font[b][k - 2] << 1 : 0, card_c[b]);
    }
    if (++c_mc == M_DONE) c_on = 1;
}
#define RTC_OP(v) (IO(13) = (v))
#define RTC_R()   (IO(5) >> 23)
#include "rtc.h"
static void ctl_step(void)
{
    static u32 ctl;                                 /* write 1's start / end of setup, for this frame */
    u32 r = c_r, ph = c_ph;
    if (ph == 1) {                                  /* the frame's inputs; setup; the left stick; the cursor */
        c_r = r = IO(4); c_set = IO(5);
        u32 touch = r >> 8 & 1, tog = c_set >> 18 & 1;
        ctl = 0;
        /* Touch: Mark Points turned on starts setup, turned off forgets the points. The Pocket writes the saved setting
         * at a launch, so the first half second's changes do nothing, nor does On while there are points */
        if (c_age < 30) { c_age++; c_tog = tog; }
        if (tog != c_tog) {
            c_tog = tog; c_walk = 0; c_end = 0;
            if (!tog) {                             /* (a running setup has nothing left to ask and ends) */
                for (u32 b = 0; b < 4; b++) c_pt[b] = PT_NONE;
                SD(PTS_W) = 0;
            } else if (SD(PTS_W) != PTS_ID) {
                for (u32 b = 0; b < 4; b++) if (c_set >> 4 * b & 15) c_walk |= 1u << b;
                if (c_walk) { c_run = 1; c_card = 5; c_on = 0; c_mc = M_DONE; ctl = W_START; }
            }
        } else if (c_run && !(c_set >> 22 & 1)) c_run = 0;   /* cancelled by a SELECT combo: the points so far stay */
        if (c_run && c_run < 4) c_run++;            /* (4: setup's picture is on screen, the card's buffer free) */

        u32 w = 0;
        for (u32 sh = 16; sh >= 10; sh -= 6) {      /* LY, LX: 16 x value / 128 */
            u32 v = r >> sh & 63;                   /* pressed below 0x40 / above 0xC0, held below 0x58 / above 0xA8 */
            w = w << 4 | (v < 16) | (v > 48) << 1 | (v < 22) << 2 | (v > 42) << 3;
        }
        c_w1 = w;
        u32 jp = c_jp, dpad = r & 15, rate = c_set >> 16 & 3;
        c_jp = r;                                   /* the cursor's rate: the frame before's sample */
        if (c_run && !rate) rate = 2;               /* (D-Pad Cursor None is for play: setup needs the cursor) */
        int dx = c_rate(jp >> 22), dy = c_rate(jp >> 27);
        u32 use = r >> 9 & 1 && (dx | dy);
        if (touch) {
            int s = "\0\1\3\6"[rate];
            dx = dpad & 4 ? -s : dpad & 8 ? s : 0;
            dy = dpad & 1 ? -s : dpad & 2 ? s : 0;
            use |= dpad && rate;
        }
        if (use) { c_x = c_add(c_x, dx, 255); c_y = c_add(c_y, dy, 191); }
        /* shown for 180 frames after its last use (the pen, touch mode coming on and setup count) */
        c_idle = use || c_run || (touch && !c_tq) || (IO(0) & S_CPEN) ? 180 : c_idle ? c_idle - 1 : 0;
        c_tq = touch;
        if (c_end) c_end--;
    } else if (ph == 2) {                           /* the face buttons: setup's walk, or the gesture */
        u32 touch = r >> 8 & 1, fb = r >> 4 & 15, hit = fb & ~c_fbq, start = c_set >> 19 & 1;
        c_fbq = touch ? fb : 15;                    /* (a button held as touch mode starts draws nothing) */
        if (c_run) {
            c_act = 0;
            if (c_walk) {
                u32 b = c_low(c_walk), no = start & ~c_start;
                if (hit >> b & 1 || no) {
                    c_pt[b] = no ? PT_NONE : c_y << 8 | c_x; pt_save();
                    c_walk &= c_walk - 1;
                    c_end = 90;                     /* (after the last: the points alone) */
                }
            } else if (!fb && !start && !c_end) { c_run = 0; ctl = W_STOP; }     /* (once released: the last press stays out of the game) */
        } else if (!touch) c_act = 0;
        else {
            u32 b, k = 0;
            for (b = 0; b < 4; b++) if (hit >> b & 1 && (k = c_set >> 4 * b & 15)) break;
            if (k) {                                /* a press starts a gesture, taking over from a running one */
                if (k >> 2 == 1) {                  /* a swipe reads on the turned screen: CW one direction on, CCW one back */
                    u32 rot = c_set >> 20 & 3;
                    k = 4 | ((k + (rot == 2 ? 1 : rot == 1 ? 3 : 0)) & 3);
                }
                c_step = c_act ? ~0u : 0;           /* (-1: the pen lifts for a frame between the two) */
                c_act = 1; c_kind = k; c_btn = b;
            } else if (c_act) {
                u32 held = fb >> c_btn & 1;
                k = c_kind; c_step++;
                if (k == K_TOUCH) c_act = held;
                else if (c_step == (k == K_RUB ? 8 : k & 4 ? 7 : 16)) { c_step = 0; c_act = k >> 2 != 1 && held; }
            }
        }
        c_start = start;
    } else if (ph == 5) {                           /* the DS's clock */
        rtc_step();
        ph = (u32)-1;
    } else if (ph == 4) {                           /* setup's picture, a step at a time; the next frame comes first */
        mark_step();
        ph = IO(0) & S_CPEND || c_mc == M_DONE ? 4 : 3;
    } else {                                        /* the pen's point and the results */
        u32 x = c_x, y = c_y, act = c_act && c_step != ~0u, col = 0, k = c_kind;
        if (act) {
            u32 p = c_pt[c_btn];
            int dx = 0, dy = 0;
            if (p != PT_NONE) { x = p & 0xFFu; y = p >> 8; }
            if (k == K_RUB) {                       /* 2 px each way in 8 steps, x and y opposite: 0 1 2 1 0 -1 -2 -1 */
                u32 a = c_step & 3;
                dx = a == 3 ? 1 : (int)a;
                if (c_step & 4) dx = -dx;
                dy = -dx;
            } else if (k & 4) { dx = (int)c_step * 16; if (!(k & 2)) dx = -dx; if (!(k & 1)) { dy = dx; dx = 0; } }
            else if (k != K_TOUCH) { const signed char *t = c_sin + (k & 1) * 16; dx = t[c_step]; dy = -t[(c_step + 4) & 15]; }
            x = c_add(x, dx, 255); y = c_add(y, dy, 191);
        }
        /* setup: the cursor in the colour of the button asked for (2 + button, its SNES colour), white past the last.
         * The picture is drawn again as the button or the card's edge changes: the first time all of it is cleared,
         * then the card's old place, when it leaves that */
        if (c_run) {
            u32 b = c_walk ? c_low(c_walk) : 4, bot = c_y < 160;
            col = c_walk ? 2 + b : 0;
            if (c_run == 4 && c_mc == M_DONE && (b != c_card || bot != c_bot)) {
                c_mw = c_card == 5 || !c_bot ? 0 : 183 * 128;
                c_me = c_card == 5 ? MARK_N : b != 4 && bot == c_bot ? 0 : c_mw + 9 * 128;
                c_card = b; c_bot = bot; c_mc = 0;
            }
            if (c_on) ctl |= W_CARD;
        }
        IO(1) = c_w1 | act << 8 | (c_idle != 0) << 9 | col << 10 | ctl | x << 16 | y << 24;
        if (!c_run || c_mc == M_DONE) ph = 4;
    }
    c_ph = ph + 1;
}
static __attribute__((noinline)) void ctl_poll(u32 st)
{
    if (!c_ph && (st & S_CPEND)) c_ph = 1;
    if (c_ph) ctl_step();
}

/* a ROM word through the cache (its block fetched if it isn't cached) */
static u32 rom_word(u32 a)
{
    u32 b = a >> 12, q = SD(TABLE_W + b);
    if (!(q & 1u << 16)) { fetch(b, 0, 0); q = SD(TABLE_W + b); }
    return SD(CACHE_W + ((q & 0x3FFFu) << 10) + ((a & 0xFFFu) >> 2));
}

/* the read-ahead fields without the plugin's table: the rule of nds_cart_cache.sv's start-up scan and the plugin's
 * .ndt (tools/pocket-plugin/src/rom.rs Rom::table): for the ARM9 and ARM7 binaries and every FAT entry, a span
 * [s, e) clipped to the ROM, each block whose first byte is in it gets min(4, blocks of the span after it); later
 * spans overwrite earlier ones; at most 4 x blocks marks. Only for a header whose CRC-16 matches. Without it every
 * field stayed 0, so the Pocket never prefetched (the maintainer's NDSPlay19 log: blocks = fetches; the core does not load
 * the .ndt yet, docs/pocket-plugin.md). The start reads the header and fetches the FAT's blocks; the marks run in
 * the background, a chunk at a time between events (a 512 MiB ROM: 128K blocks, seconds on SERV, during the
 * game's logos) */
static u32 budget, sc_i, sc_n, sc_fo, sc_b, sc_se, sc_end;
/* a cached ROM word, or 0 when its block is not cached (the scan then stops) */
static u32 cword(u32 a, u32 *v)
{
    u32 q = SD(TABLE_W + (a >> 12));
    if (!(q & 1u << 16)) return 0;
    *v = SD(CACHE_W + ((q & 0x3FFFu) << 10) + ((a & 0xFFFu) >> 2));
    return 1;
}
static u32 scan_start(void)
{
    u32 c = 0xFFFF;                                 /* the header's CRC-16 (0x15E) over 0x000-0x15D */
    for (u32 i = 0, w = 0; i < 0x15E; i++) {
        if (!(i & 3)) w = rom_word(i);
        c ^= w >> 8 * (i & 3) & 0xFFu;
        for (u32 k = 0; k < 8; k++) c = c & 1 ? c >> 1 ^ 0xA001u : c >> 1;
    }
    if (c != (rom_word(0x15C) >> 16)) return 0;
    u32 fo = rom_word(0x48), fs = rom_word(0x4C);
    if (fo >= rom_size || (fo & 3)) fs = 0;
    if (fs > rom_size - fo) fs = rom_size - fo;
    sc_fo = fo; sc_n = 2 + (fs >> 3);               /* spans: ARM9, ARM7, the FAT's entries */
    for (u32 a = fo; a < fo + (fs & ~7u); a += 4096) rom_word(a);
    if (fs & ~7u) rom_word(fo + (fs & ~7u) - 4);
    budget = nblocks * 4; sc_i = 0; sc_b = sc_se = 0;
    return 1;
}

/* up to 64 marks; 0 when the scan is done */
static u32 scan_step(void)
{
    for (u32 k = 0; k < 64; k++) {
        if (sc_b == sc_se) {                        /* the next span */
            if (sc_i == sc_n || budget == 0) return 0;
            u32 s, e, a = sc_i < 2 ? 0x20 + 0x10 * sc_i : sc_fo + 8 * (sc_i - 2);
            sc_i++;
            if (!cword(a, &s) || !cword(sc_i <= 2 ? a + 12 : a + 4, &e)) return 0;   /* the FAT's block was evicted */
            if (sc_i <= 2) e += s;                  /* the binaries: offset and size */
            if (e > rom_size) e = rom_size;
            if (s >= e) continue;
            sc_b = (s + 0xFFFu) >> 12; sc_se = (e + 0xFFFu) >> 12;
            sc_end = sc_se - sc_b > budget ? sc_b + budget : sc_se;
            budget -= sc_end - sc_b;
            continue;
        }
        if (sc_b == sc_end) { sc_b = sc_se; continue; }   /* capped */
        u32 r = sc_se - 1 - sc_b;
        SD8(TABLE_W + sc_b)[3] = (r > 4 ? 4 : r) << 5;  /* byte 3: the cached bit and slot stay */
        sc_b++;
    }
    return 1;
}

/* the background prefetch's marker: mark its run cached (or drop it on an error) */
static void finish_prefetch(u32 st)
{
    pf_fly = 0;
    IO(6) = C_LANDED;
    lb = pf_lb;
    if (st & S_MKERR) {                             /* dropped: the stream's demand miss on it continues it */
        if (s_trig[pf_k] == pf_lb) { s_next[pf_k] = pf_lb; s_trig[pf_k] = NONE; }
        return;
    }
    mark_valid();
}

void main(void)
{
    rtc_init();                                     /* (before C_READY, which the DS's boot program waits for) */
    rom_size = IO(1);
    SLOTS = IO(2) >> 18;
    nblocks = (rom_size >> 12 & 0x3FFFFu) + ((rom_size & 0xFFFu) != 0);
    if (SD(NDT_W) == 0x3154444Eu && SD(NDT_W + 1) == 1 && SD(NDT_W + 3) == rom_size)
        SD(NDT_W) = 0;                              /* the plugin's table: use it once */
    else {
        for (u32 b = 0; b < nblocks; b++) SD(TABLE_W + b) = 0;
        scanning = PREFETCH && scan_start();
    }
    for (u32 k = 0; k < NS; k++) { s_next[k] = NONE; s_trig[k] = NONE; }
    pt_load();
    c_tog = IO(5) >> 18 & 1;
    c_x = 128; c_y = 96; c_jp = 0x10u << 27 | 0x10u << 22;   /* (sticks centred; c_fbq follows at the first frame, touch off) */
    IO(6) = C_READY;                                /* (controls frames from here) */
    if (PREFETCH) IO(5) = 1u << 29;                 /* new-block events */

    for (;;) {
        /* the scan yields to a waiting client (a miss, a hold), not to new-block events: those wait a chunk */
        if (c_ph && !(IO(0) & (S_MISS | S_HOLD | S_SEEN))) { ctl_step(); continue; }
        if (scanning && !(IO(0) & (S_MISS | S_HOLD | S_CPEND))) { scanning = scan_step(); continue; }
        u32 st = IO(3);                             /* waits for a miss, a trigger, a held client or a controls frame */
        if (st & S_SEEN) {                          /* the client moved to another cached block */
            IO(6) = C_SEEN;
            u32 b = IO(2) & 0x3FFFFu;
            now++;
            for (u32 k = 0; k < NS; k++)            /* in a stream's last prefetched run: fetch the next */
                if (s_trig[k] != NONE && b >= s_trig[k] && b < s_next[k]) {
                    s_trig[k] = NONE; s_used[k] = now;
                    s_ahead[k] = ramp(s_ahead[k]);
                    due(k);
                }
        } else if (st & S_MISS) {
            if (pf_fly) {                           /* the prefetch's command first, then look again */
                while (!((st = IO(0)) & S_MK)) ctl_poll(st);
                finish_prefetch(st);
                IO(6) = C_MISS;
            } else {
                u32 b = st & 0x3FFFFu, f = NS;
                now++;
                for (u32 k = 0; k < NS; k++) if (s_next[k] == b) f = k;   /* a stream that outran its prefetch */
                if (f == NS) {                      /* a new one, in the least recently used entry */
                    f = 0;
                    for (u32 k = 1; k < NS; k++) if (s_used[k] < s_used[f]) f = k;
                    s_ahead[f] = 0;
                } else s_ahead[f] = ramp(s_ahead[f]);
                s_used[f] = now; s_trig[f] = NONE; s_due[f] = 0;
                u32 c = fetch(b, 0, AHEAD);
                IO(7) = run_slot[0];                /* read it from its first slot */
                s_next[f] = c ? b + run_n : NONE;
                if (PREFETCH) due(f);
            }
        } else if (st & S_HOLD) {                   /* the client waits: the prefetch's marker or the next prefetch */
            if (pf_fly && (st & S_MK))
                finish_prefetch(st);
            else if ((st & S_DUE) && !pf_fly) {
                IO(6) = C_UNDUE;
                prefetch();
            }
            IO(6) = C_GO;
        } else if (st & S_CPEND) c_ph = 1;
    }
}
