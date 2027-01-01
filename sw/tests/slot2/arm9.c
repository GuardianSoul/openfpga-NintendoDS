/* slot2.nds: a GBA slot detector: what is in slot 2, live, on the Pocket (Core Setting GBA Slot: Cartridge) or on a DS. A GBA cartridge's title,
   code, maker and header sum; anything unknown by its raw values. For people who own a DS accessory: Paddle Controller (Taito), Guitar Grip, Motion Pack (Tony Hawk's Motion), Rumble Pak, Easy Piano, Memory Expansion Pak, Slide Controller. The addresses and bits are those
   DeSmuME, melonDS and BlocksDS document. The slot is read as slowly as EXMEMCNT allows, with PHI at 4.19 MHz (the paddle needs it). */
#include "../common/con.h"

#define EXMEMCNT R16(0x04000204)
#define ROM16(a) R16(0x08000000 + (a))
/* A line that nothing drives keeps the halfword address on a DS (on the Pocket core it reads 1): with an address of all ones both read the lines
   that an accessory pulls low, and nothing else (GBATEK: a Rumble Pak's halfword i reads i & FFFD on a DS, so 0000 at 0). */
#define ONES 0x1FFFE
#define SAV8(a)  R8(0x0A000000 + (a))
enum { EMPTY, GAME, PADDLE, GRIP, MOTION, RUMBLE, OTHER, PIANO, MEMPAK, SLIDE };
#define KEYBOARD ROM16(0x1FFFFFE)                      /* Easy Piano: a pressed key pulls its line low, lines 11 and 12 are always low */
static const char *const name[] = { "Nothing found", "GBA cartridge", "Paddle Controller", "Guitar Grip", "Motion Pack", "Rumble Pak", "Something else", "Easy Piano", "Memory Expansion Pak", "Slide Controller" };

/* The Memory Expansion Pak has a header without a title or code; its 8 MB at 0x09000000 answer once 1 is written to 0x08240000. */
static int mempak(void)
{
    u16 c = ROM16(0xAC);
    if (c != 0xFFFF && c != 0) return 0;              /* a game's code: nothing is written to a game */
    ROM16(0x240000) = 1;
    ROM16(0x1000000) = 0x5AA5; ROM16(0x1000002) = 0xC33C;
    return ROM16(0x1000000) == 0x5AA5 && ROM16(0x1000002) == 0xC33C;
}

/* The Slide Controller (Slide Adventure MAGKID): a mouse sensor (ADNS-2030) behind a latch that every ROM write sets: bit 0 the serial data, 1 its
   clock, 2 the sensor's power, 3 the data's direction (1: to the sensor), 8 the motor. It answers no ROM read below 0x08100000, so it looks like
   nothing until its sensor is asked for its number (3). */
static u32 motor;
static void us(u32 n)
{
    TM_CNT_H(3) = 0; TM_CNT_L(3) = 0; TM_CNT_H(3) = 0x81;             /* 1.9 us a count */
    while (TM_CNT_L(3) <= n / 2 + 1);
}
static void lat(u32 v) { ROM16(0) = v | motor; us(2); }
static int sensor(int reg)
{
    int v = 0;
    for (int i = 7; i >= 0; i--) { u32 d = reg >> i & 1; lat(0xC | d); lat(0xE | d); }
    lat(6); us(120);                                  /* the sensor's time to look it up: 100 us */
    for (int i = 0; i < 8; i++) { lat(4); v = v << 1 | (ROM16(0x100000) & 1); lat(6); }
    us(120);
    return v;
}
static int slider(u16 id, u16 h)                      /* once a frame */
{
    static int t, found;
    if (id != 0xFFFF || (h != 0xFFFF && h != 0x59)) { t = 0; found = 0; return 0; }
    if (found) {
        found = sensor(0) == 3 ? 4 : found - 1;       /* pulled out: three wrong answers in a row */
        if (found == 1) t = found = 0;
        return found != 0;
    }
    if (++t == 1) { motor = 0; lat(2); }              /* power off, then on, so its bit counter starts at 0 */
    else if (t == 4) lat(6);
    else if (t == 12) {
        t = 0;
        if (sensor(0) == 3 && sensor(0) == 3) found = 4;
    }
    return found != 0;
}

static int what(u16 id, u16 h, int last)
{
    if ((h & 0xFF) == 0x96) return last == GAME || last == MEMPAK ? last : mempak() ? MEMPAK : GAME;
    if ((id & 0x9800) == 0x8000) return PIANO;        /* (0xE7FF with no key pressed) */
    if (id == 0xEFFF) return PADDLE;
    if (id == 0xF9FF) return GRIP;
    if (id == 0xFCFF) return MOTION;
    if (id == 0xFFFF) return EMPTY;
    if (id == 0) return OTHER;
    if (id == 0xFFFD && ROM16(ONES + 0x20000) == id) return RUMBLE;
    return OTHER;
}

static void text(char *o, u32 a, int n)               /* header characters */
{
    for (int i = 0; i < n; i++) {
        u8 c = ROM16((a + i) & ~1u) >> ((a + i) & 1) * 8;
        o[i] = c >= 0x20 && c < 0x7F ? c : ' ';
    }
    o[n] = 0;
}

int main(void)
{
    con_init();
    EXMEMCNT = (EXMEMCNT & 0xFF00) | 0x2F;            /* the ARM9's slot; 18 cycles, PHI 4.19 MHz */
    int force = 0, last = -1, changes = 0, lo = 0, hi = 0;
    u32 frame = 0, old = 0, keysq = 0x3FF;
    con_puts(TOP, 1, 1, PAL_WHITE, "GBA SLOT DETECTOR");
    for (;;) {
        wait_vblank();
        u32 keys = ~R16(0x04000130) & 0x3FF, down = keys & ~keysq;
        keysq = keys;
        u16 id = ROM16(ONES), h = ROM16(0xB2);           /* (read again every frame: things may be put in while it runs) */
        if (down & 8) force = !force;                 /* START: the Rumble Pak's page whatever was recognized (never with a cartridge) */
        int k = !force && slider(id, h) ? SLIDE : what(id, h, last);
        if (force && k != GAME && k != MEMPAK) k = RUMBLE;
        if (k != last) {
            con_clear(BOTTOM);
            last = k, changes = 0, old = 0, lo = 0xFFFF, hi = 0;
        }
        con_printf(TOP, 1, 4, k == EMPTY ? PAL_RED : k == OTHER ? PAL_YELLOW : PAL_GREEN, "%s         ", name[k]);
        con_printf(TOP, 1, 6, PAL_WHITE, "ID     %04x %04x %04x", id, ROM16(0), ROM16(0x1FE));
        con_printf(TOP, 1, 7, PAL_WHITE, "HEADER %04x", h);
        con_puts(TOP, 1, 20, PAL_WHITE, force ? "START: back      " : "START: Rumble Pak");
        con_printf(TOP, 1, 22, PAL_WHITE, "FRAME  %d", frame++);
        u32 now = 0;
        if (k == PADDLE) {
            if (down & 2) SAV8(0) = 0;                /* B: the count back to 0 */
            now = SAV8(0) | SAV8(1) << 8;
            con_puts(BOTTOM, 1, 1, PAL_WHITE, "Turn the knob both ways");
            con_printf(BOTTOM, 1, 4, PAL_GREEN, "POSITION %d     ", now);
            con_puts(BOTTOM, 1, 9, PAL_WHITE, "B: back to 0");
        } else if (k == GRIP) {
            now = ~SAV8(0) & 0xFF;
            con_puts(BOTTOM, 1, 1, PAL_WHITE, "Press the four buttons");
            con_printf(BOTTOM, 1, 4, now & 0x40 ? PAL_GREEN : PAL_WHITE, "GREEN  %s", now & 0x40 ? "ON " : "off");
            con_printf(BOTTOM, 1, 5, now & 0x20 ? PAL_GREEN : PAL_WHITE, "RED    %s", now & 0x20 ? "ON " : "off");
            con_printf(BOTTOM, 1, 6, now & 0x10 ? PAL_GREEN : PAL_WHITE, "YELLOW %s", now & 0x10 ? "ON " : "off");
            con_printf(BOTTOM, 1, 7, now & 0x08 ? PAL_GREEN : PAL_WHITE, "BLUE   %s", now & 0x08 ? "ON " : "off");
        } else if (k == MOTION) {
            /* two bits a read, 17 reads a round: 0, then FF, X, Y, Z from the top bits down */
            u8 v[40];
            int p;
            for (int i = 0; i < 40; i++) v[i] = SAV8(0);
            for (p = 0; p < 17; p++)
                if (v[p] == 0 && (v[p + 1] & v[p + 2] & v[p + 3] & v[p + 4]) == 3 && v[p + 17] == 0) break;
            con_puts(BOTTOM, 1, 1, PAL_WHITE, "Tilt and turn the Pocket");
            if (p < 17) {
                for (int a = 0; a < 3; a++) {
                    u8 *q = v + p + 5 + 4 * a;
                    u32 x = (q[0] & 3) << 6 | (q[1] & 3) << 4 | (q[2] & 3) << 2 | (q[3] & 3);
                    con_printf(BOTTOM, 1, 4 + a, PAL_GREEN, "%s %d   ", a == 0 ? "X" : a == 1 ? "Y" : "Z", x);
                    now = now << 8 | x;
                }
            } else
                con_puts(BOTTOM, 1, 4, PAL_RED, "No values found");
            for (int i = 0; i < 34; i++) con_printf(BOTTOM, 1 + i % 17, 9 + i / 17, PAL_WHITE, "%x", v[i] & 15);
        } else if (k == RUMBLE) {
            /* It has power, ground, /WR and AD1 alone (GBATEK): /WR's rising edge latches AD1, and every change moves the actuator. No /CS and no
               /RD, so it reads FFFD without power too, and a save write moves it as well (AD1 is then address bit 1). */
            static u32 n;
            static int s;
            int want = keys & 0x303 ? keys & 2 ? frame >> 3 & 1 : keys & 0x100 ? !s : frame & 1 : 0;
            con_puts(BOTTOM, 1, 1, PAL_WHITE, "Hold one: it must shake");
            con_puts(BOTTOM, 1, 3, PAL_WHITE, "A: fast");
            con_puts(BOTTOM, 1, 4, PAL_WHITE, "B: slow ticks");
            con_puts(BOTTOM, 1, 5, PAL_WHITE, "R: faster");
            con_puts(BOTTOM, 1, 6, PAL_WHITE, "L: fast, save area");
            for (int i = keys & 0x100 ? 4 : 1; i; i--) {                  /* R: four changes a frame */
                if (want == s) break;
                s = want; n++;
                if (keys & 0x200) SAV8(s ? 2 : 0) = 0;
                else ROM16(0) = s ? 2 : 0;
                if (i > 1) { us(3600); want = !s; }
            }
            con_printf(BOTTOM, 1, 9, PAL_GREEN, "SENT %d   ", n);
            now = keys & 0x303;
        } else if (k == SLIDE) {
            static int x, y;
            if (changes == 0 && old == 0) x = y = 0;
            if (down & 2) x = y = 0;
            motor = (keys & 1) << 8;
            int m = sensor(2);
            if (m & 0x80) x += (s8)sensor(3), y += (s8)sensor(4);
            now = (x & 0xFFFF) | y << 16;
            con_puts(BOTTOM, 1, 1, PAL_WHITE, "Slide it over a table");
            con_printf(BOTTOM, 1, 4, PAL_GREEN, "X %d      ", x);
            con_printf(BOTTOM, 1, 5, PAL_GREEN, "Y %d      ", y);
            con_printf(BOTTOM, 1, 7, PAL_WHITE, "SURFACE %d   ", sensor(5));
            con_puts(BOTTOM, 1, 9, PAL_WHITE, "Hold A: it must shake");
            con_puts(BOTTOM, 1, 10, PAL_WHITE, "B: back to 0");
        } else if (k == PIANO) {
            static const char *const key[13] = { "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B", "C" };
            now = ~KEYBOARD & 0x67FF;                 /* bits 0 to 10, 13 and 14 */
            con_puts(BOTTOM, 1, 1, PAL_WHITE, "Press every key");
            for (int i = 0; i < 13; i++) {
                int on = now >> (i < 11 ? i : i + 2) & 1;
                con_printf(BOTTOM, 1 + 4 * (i % 7), 4 + 2 * (i / 7), on ? PAL_GREEN : PAL_WHITE, "%s%s ", key[i], on ? "*" : " ");
            }
        } else if (k == MEMPAK) {
            static u32 at, bad;                       /* 32-bit and 16-bit writes, all over its 8 MB */
            if (changes == 0 && old == 0) at = bad = 0;
            for (int i = 0; i < 64; i++) {
                u32 a = (at + i) * 0x1F354 & 0x7FFFFC, v = a * 0x9E3779B1u ^ frame;
                R32(0x09000000 + a) = v;
                if (R32(0x09000000 + a) != v) bad++;
                ROM16(0x1000000 + a + 2) = v;
                if (R32(0x09000000 + a) != ((v & 0xFFFF) | v << 16)) bad++;
            }
            at += 64; now = at;
            con_puts(BOTTOM, 1, 1, PAL_WHITE, "Testing its 8 MB");
            con_printf(BOTTOM, 1, 4, PAL_WHITE, "TESTS   %d", at);
            con_printf(BOTTOM, 1, 5, bad ? PAL_RED : PAL_GREEN, "ERRORS  %d   ", bad);
        } else if (k == GAME) {
            char t[13], c[5], m[3];
            u32 sum = 0x19;                           /* the header's own check: bytes A0 to BC, with BD, make 0 */
            text(t, 0xA0, 12); text(c, 0xAC, 4); text(m, 0xB0, 2);
            for (u32 a = 0xA0; a < 0xBE; a++) sum += ROM16(a & ~1u) >> (a & 1) * 8 & 0xFF;
            con_printf(BOTTOM, 1, 1, PAL_WHITE, "TITLE   %s", t);
            con_printf(BOTTOM, 1, 2, PAL_WHITE, "CODE    %s", c);
            con_printf(BOTTOM, 1, 3, PAL_WHITE, "MAKER   %s", m);
            con_printf(BOTTOM, 1, 4, PAL_WHITE, "VERSION %d", ROM16(0xBC) & 0xFF);
            con_printf(BOTTOM, 1, 6, sum & 0xFF ? PAL_RED : PAL_GREEN, "HEADER  %s", sum & 0xFF ? "BAD " : "GOOD");
        } else {                                      /* nothing or something unknown: what the slot reads */
            con_puts(BOTTOM, 1, 1, PAL_WHITE, k == EMPTY ? "Set GBA Slot to Cartridge" : "Send a photo of both screens");
            con_puts(BOTTOM, 1, 3, PAL_WHITE, "ROM");
            for (int i = 0; i < 4; i++) con_printf(BOTTOM, 1 + 5 * i, 4, PAL_WHITE, "%04x", ROM16(2 * i));
            for (int i = 0; i < 4; i++) con_printf(BOTTOM, 1 + 5 * i, 5, PAL_WHITE, "%04x", ROM16(0x1000 << 2 * i));
            con_puts(BOTTOM, 1, 7, PAL_WHITE, "SAVE");
            for (int i = 0; i < 8; i++) con_printf(BOTTOM, 1 + 3 * i, 8, PAL_WHITE, "%02x", SAV8(i));
            now = SAV8(0);
        }
        if (k != EMPTY && k != GAME) {
            if (now != old) changes++;
            if (now < (u32)lo) lo = now;
            if (now > (u32)hi) hi = now;
            old = now;
            con_printf(BOTTOM, 1, 14, PAL_WHITE, "CHANGES %d   ", changes);
            if (k == PADDLE) con_printf(BOTTOM, 1, 15, PAL_WHITE, "LOWEST %d  HIGHEST %d    ", lo, hi);
        }
    }
}
