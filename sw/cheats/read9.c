// The ARM9's half, at every start of the DS, before the game or the DS's firmware (sw/boot/boot9.s): the Cheat Manager's file
// (CheatManager_Pocket docs/cheat-file.md), this game's codes into the SRAM, cheats on. No file, or a wrong one: no cheats.
#include "cheat.h"
#define FILE9 0x06844000u
#define PROG9 0x06840000u
#define SRAM9 0x03828000u
enum { FILE_MAX = 0x6000 };
#define F(o) R32(FILE9 + (o))
// the path of the started file, which SERV's firmware has put behind the cheat file (sw/scpu/cache.c CHT_NM): up to 256 bytes, then 0
#define NAME9 0x0684A000u
// the name check: sum * 33 + byte over the name without its folder and its extension (what stands after the last / and before the last .
// behind it), the bytes as they are on the card. 0: no name
static u32 name_sum(void)
{
    u32 s = 0, cut = 0, dot = 0;
    for (u32 i = 0; i < 256; i++)
    {
        u32 w = R32(NAME9 + (i & ~3u)), c = w >> 8 * (i & 3) & 0xFF;
        if (!c) break;
        if (c == '/') { s = dot = 0; continue; }
        if (c == '.') { cut = s; dot = 1; }
        s = s * 33 + c;
    }
    return dot ? cut : s;
}
// Files the Pocket did not load (0x04000F18 bits 4:2, core_top_ds fs_miss: bios9.bin, bios7.bin, firmware.bin). Both places for each are
// optional to the Pocket (Assets/nds/common and its folder bios), so it says nothing itself: the top screen says which, and the DS
// stays there. VRAM bank A as a bitmap (DISPCNT's VRAM display); nothing of the DS has started yet
#include "font.h"
static void line(u32 y, const char* t)
{
    for (u32 x = 16; *t; t++, x += 8)
    {
        u32 c = (u8)*t - 32;                                   // (the font: space to _)
        for (u32 r = 0; r < 8; r++) for (u32 b = 0; b < 8; b++)
            if (font8x8[c][r] << b & 0x80) R16(0x06800000u + 2 * ((y + r) * 256 + x + b)) = 0xFFFF;
    }
}
static void missing(u32 m)
{
    R8(0x04000240u) = 0x80;
    for (u32 i = 0; i < 256 * 192 * 2; i += 4) R32(0x06800000u + i) = 0x80008000;
    line(40, "FILES MISSING:");
    u32 y = 56;
    if (m & 1) { line(y, "- BIOS9.BIN"); y += 12; }
    if (m & 2) { line(y, "- BIOS7.BIN"); y += 12; }
    if (m & 4) line(y, "- FIRMWARE.BIN");
    line(108, "PUT THEM ON THE SD CARD IN"); line(120, "ASSETS/NDS/COMMON/BIOS"); line(132, "AND START THE CORE AGAIN.");
    R32(0x04000304u) = 0x8203;
    R32(0x04000000u) = 0x00020000;
    for (;;) ;
}
static void program(void) { for (u32 i = 0; i < 0x800; i += 4) R32(SRAM9 + i) = R32(PROG9 + i); }
void read9(void)
{
    u32 m = R32(CTL - 4) >> 2 & 7;
    if (m) missing(m);
    struct list* l = LIST9;
    u32 len = F(0x10), tab = F(8), games = F(12);
    u32 start = R32(CTL - 4) & 2 ? 0 : RUNS;                // 0x04000F18 bit 1: the DS's own menu first
    if (R32(CTL) & CH_ON)                                   // the DS started again: its codes are in the SRAM; the program anew
    {
        program();
        if (l->id == R32(HDR + 12)) { l->started = start; return; }
    }
    l->id = l->n = l->started = 0;
    u32 ok = F(0) == 0x31544843 && F(4) == 0x0053444E && len <= FILE_MAX && !(tab & 3) && tab <= len && games <= (len - tab) / 32;
    u32 id = R32(HDR + 12), rev = R8(HDR + 0x1E), g = 0;
    if (ok)
    {
        // The game of this copy first (bytes 12-15: the sum of the file's name, the code not compared), then the one for all copies:
        // ADME.1 (or .0), then ADME (2026-12-24: one list a copy). The first that fits. One for all copies without codes is
        // passed over; one of this copy without codes counts: no cheats (the manager writes none: such a copy has no entry)
        u32 name = name_sum();
        for (u32 pass = name ? 0 : 1; pass < 3 && !g; pass++)
        {
            u32 want = pass == 2 ? 0 : '.' | ('0' + rev) << 8;
            if (pass == 1 && rev >= 10) continue;
            for (u32 i = 0, e = tab; i < games; i++, e += 32)
                if (pass ? F(e) == id && F(e + 4) == want && !(F(e + 8) | F(e + 12)) && F(e + 20) : F(e + 12) == name) { g = e; break; }
        }
    }
    if (g)
    {
        u32 o = F(g + 16), n = F(g + 20), sum = F(g + 24);
        if (!(o & 3) && o <= len && n <= CODES_MAX && n <= (len - o) / 8 && n)
        {
            for (u32 i = 0; i < 2 * n; i++) { u32 w = F(o + 4 * i); l->code[i] = w; }
            for (u32 i = 0; i < 2 * n; i++) sum -= l->code[i];             // (as the SRAM has them)
            // C1 and C2 (NitroHax's own: a call, machine code) have lines of data behind them that would run as codes: not this
            // list. (E's data, which may look like them, is passed over as run7.s does)
            for (u32 i = 0; i < n; i++)
            {
                u32 a = l->code[2 * i], y = l->code[2 * i + 1];
                if (a >> 24 == 0xC1 || a >> 24 == 0xC2) { sum = 1; break; }
                if (a >> 28 == 14) i += y / 8 + ((y & 7) != 0);
            }
            if (!sum)
            {
                program();
                l->id = id; l->n = n; l->started = start; l->counter = 0;
                R32(FILE9) = 0;
                R8(CTL + 3) = CH_ACK;
                return;
            }
        }
    }
    R32(FILE9) = 0;                     // read once: a later start without a file must not find it in the SDRAM
}
