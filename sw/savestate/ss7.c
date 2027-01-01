#include "ss.h"
#define S ((struct ss*)0xEE00)
#define SH 0xE800u                      // the registers as last written (ss9.c's copy for a restore)
static u32 sh16(u32 a) { return *(vu16*)(SH + a); }
static u32 sh32(u32 a) { return *(vu32*)(SH + a); }
static __attribute__((noinline)) void b16(u32 a) { R16(IO + a) = sh16(a); }        // the register back as last written
static __attribute__((noinline)) void b32(u32 a) { R32(IO + a) = sh32(a); }

static void spi_wait(void)
{
    while (R16(IO + 0x1C0) & 0x80)
        ;
}
static u32 pm(u32 reg, u32 v)           // the power manager over the SPI bus: its register, then the byte
{
    R16(IO + 0x1C0) = 0x8802; R16(IO + 0x1C2) = reg; spi_wait();
    R16(IO + 0x1C0) = 0x8002; R16(IO + 0x1C2) = v; spi_wait();
    return R16(IO + 0x1C2) & 0xFF;
}

// The sound channels' places. The DS shows how far a channel has played nowhere, and one started again plays from its start,
// while the timers go on where they were. A game that streams its sound fills one half of a looping channel's buffer while the
// other plays, by a timer: with the two apart each half would begin with old sound for as long as the stream runs. So, all
// silent and with ARM7 timer 0 counting the engine's steps (1,024 clocks each):
//  measure: every running channel plays on fast to its end, as a one-shot. What was left is the time until its busy bit falls;
//  put back: every channel starts, each at its own time, plays fast, and all are at their places in the same step.
// A channel of PSG or noise has no place. Channels 1 and 3 start with the captures they play, as those have to stay together.
#define CH(c) (IO + 0x400 + 16 * (c))
#define T0 R16(IO + 0x100)

// the channel's registers but SOUNDxCNT, its timer for 2^n samples a step: the slowest that plays it all in 4,096 steps, or 256.
// (not 2,048: 400,000 samples of PCM8 then take 256 a step, 64 words of main RAM, and the engine fell 23 % behind timer 0 on NDSPlay110: every place came out short, sssnd FAIL)
// Returns those steps; 0: no place (or over a million samples)
static u32 fast(u32 c)
{
    u32 a = 0x400 + 16 * c, v = S->snd[c], f = v >> 29 & 3, r = 512;
    u32 l = ((sh32(a + 12) & 0x3FFFFF) + sh16(a + 10)) << 3 >> (f ? f == 2 ? 0 : 2 : 1);
    b32(a + 4); b32(a + 8); b32(a + 12);
    if (!(v >> 31) || f == 3 || (c < 4 && (c & 1) && (sh16(0x508) >> (c & 2 ? 8 : 0) & 0x80))) return 0;
    while (r > 2 && l > 4096) { l >>= 1; r >>= 1; }
    R16(CH(c) + 8) = -r;
    return l > 4096 ? 0 : l;
}
static void steps(u32 v) { R16(IO + 0x500) = v; R16(IO + 0x102) = 0; R32(IO + 0x100) = 0x830000; }     // SOUNDCNT, volume 0; timer 0 from 0

static void places(void)
{
    u32 on = 0, all[16];
    for (u32 c = 0; c < 16; c++)
    {
        S->pos[c] = all[c] = fast(c);
        if (all[c]) on |= 1u << c;
        R32(CH(c)) = all[c] ? (S->snd[c] & 0xE0000000) | 0x10000000 : 0;    // (as its busy bit stays, it keeps its place)
    }
#ifdef SND_LEFT_MUT                     // (mutant: a level from before the load sounds on where the state sets a channel's hold bit)
    if (S->go == GO_LOAD) return;
#endif
    steps(0x8000);
    // (a register waits for the channel the engine is at, up to 0.8 of a step: only those that play are looked at, each with its own time)
    do
        for (u32 c = 0; c < 16; c++)
            if (on >> c & 1)
            {
                u32 b = R32(CH(c)) >> 31, t = T0, p = all[c] > t ? all[c] - t : 0;
                if (!b) { on &= ~(1u << c); p = (p + S->pos[c]) >> 1; }      // (it ended between the last look and this one)
                S->pos[c] = p;
            }
    while (on && T0 < 0x1800);
}

static void put_back(void)
{
    // A channel that is off, without the hold bit, forgets its level in the engine's next step (sound.sv HOLD_DS 2), and steps go
    // through the channels only with SOUNDCNT on: two steps at least, whatever the state plays. A level the state held is lost: silent
#ifdef SND_LEFT_MUT
    u32 on = 0, last = 0;
#else
    u32 on = 0, last = 2;
#endif
    for (u32 c = 0; c < 16; c++)
    {
        R32(CH(c)) = 0;
#ifdef SS_PLACE_MUT
        S->pos[c] = 0;                  // (mutant: from the start, as before)
#endif
        if (!fast(c)) S->pos[c] = 0;
        if (S->pos[c] > last) last = S->pos[c];
    }
    steps(0x8000);
    do
        for (u32 c = 0; c < 16; c++)
            if (S->pos[c] && !(on >> c & 1) && S->pos[c] + T0 >= last) { on |= 1u << c; R32(CH(c)) = S->snd[c]; }
    while (T0 < last);
    R16(IO + 0x500) = 0;                // (it holds every channel where it is)
#ifndef SS_TM0_MUT                      // (mutant, as before: timer 0 still runs, and a running timer takes no new count: the game's goes on from about 0)
    R16(IO + 0x102) = 0;
#endif
    for (u32 c = 0; c < 16; c++) { b16(0x408 + 16 * c); if (!(on >> c & 1)) R32(CH(c)) = S->snd[c]; }
}

u32 main7(void)
{
    u32 st = R32(CTL), slept = st & S_SLEEP;
    // bit 0: the SPI bus (firmware, touch, power manager) idle; bit 1: the card, if the ARM7's, with no ROM transfer and no
    // save command under way (busy, or the chip held selected: AUXSPICNT bits 13 and 6)
    u32 a = R16(IO + 0x1A0);
    // bit 0 too: no transfer with the clock (0x138 bit 2, its chip select)
    S->quiet7 = !((R16(IO + 0x1C0) & 0x880) | (R16(IO + 0x138) & 4)) |
                !((R16(IO + 0x204) & 0x800) && ((R32(IO + 0x1A4) >> 31 && !(st & S_LOAD)) || (a & 0x80) || (a & 0x2040) == 0x2040)) << 1;
    if (st & S_LOAD) { S->rom7 = R32(IO + 0x1A4); S->aux7 = a | R16(IO + 0x204) << 16; }
    S->in7 = 1;
    for (;;)
    {
        st = R32(CTL);
        if (S->go) break;
        if (!(st & (S_TRAP | S_RUN))) { S->in7 = 0; return slept; }        // not yet: the DS goes on
    }
    // stop what runs by itself, keeping what the save needs
    S->slept = slept;
    for (u32 i = 0; i < 4; i++)
    {
        S->c7.tmr[i] = R16(IO + 0x100 + 4 * i); S->c7.dma[i] = R32(IO + 0xB8 + 12 * i);
        R16(IO + 0x102 + 4 * i) = 0;
        if (S->go != GO_LOAD || (S->c7.dma[i] >> 28 & 3) != 2) R32(IO + 0xB8 + 12 * i) = 0;    // (a card's DMA: ss9.c)
    }
    S->if7 = R32(IO + 0x214);
    for (u32 i = 0; i < 16; i++) S->snd[i] = R32(IO + 0x400 + 16 * i);
    R16(IO + 0x500) = 0;                // (it holds every channel and capture where it is, sound.sv)
    R16(IO + 0x508) = 0;
    u32 n = 0;
    if (R16(IO + 0x184) & 0x8000) while (!(R16(IO + 0x184) & 0x100) && n < 16) S->c7.rx[n++] = R32(0x04100000);
    S->c7.rxn = n;
    if (S->go == GO_LOAD)               // a transfer cut short
    {
        spi_wait();
        R16(IO + 0x1C0) = 0x8000; R16(IO + 0x1C2) = 0; spi_wait();     // (a byte without the hold: the chip is let go)
    }
    R16(IO + 0x1C0) = 0x8000;
    S->pm0 = pm(0x80, 0);               // (a load the ARM9 takes brings its own)
    pm(0, S->pm0 & ~0xCu);              // both screens dark meanwhile (first: the ARM9 has its displays off, white)
    places();
    S->at7 = 1;
    while (S->at9 < 2) ;

    // (a load the ARM9 has refused is a save from here on: S->go)
    // the registers back (the order of census's io7.txt: tools/melonds-census/export_state.cpp)
    b16(0x304);
    b16(0x206);
    b16(0x134);
    R8(IO + 0x300) = *(vu8*)(SH + 0x300);
    if (S->go == GO_LOAD) { b16(0x308); b16(0x504); }
    put_back();
    for (u32 c = 0; c < 2; c++) { b32(0x510 + 8 * c); b16(0x514 + 8 * c); }
    b16(0x508);
    for (u32 i = 0; i < 4; i++)
    {
        u32 a = 0xB0 + 12 * i, cnt = S->c7.dma[i];
        if (!((cnt >> 28) & 3)) cnt &= 0x7FFFFFFF;
        if (S->go == GO_LOAD) R32(IO + a + 8) = 0;
        if (R32(IO + a + 8) >> 31) continue;
        b32(a); b32(a + 4); R32(IO + a + 8) = cnt;
    }
    R16(IO + 0x180) = sh16(0x180) & 0x4F00;
    R16(IO + 0x184) = (sh16(0x184) & 0x8404) | 8;
    R16(IO + 4) = sh16(4) & 0xFFB8;              // (bit 7 is the line match's bit 8)
    b16(0x132);
    n = 0;
    if (S->go == GO_LOAD) n = if_back(S->if7);
    b16(0x500);
    // the timers last: one whose flag is still to raise overflows once more first (ss9.c)
    for (u32 i = 0; i < 4; i++, n >>= 1)
    {
        u32 a = IO + 0x100 + 4 * i, on = sh16(0x102 + 4 * i);
        if (n & 1) RAISE(a);
        R16(a) = S->c7.tmr[i]; R16(a + 2) = on; R16(a) = sh16(0x100 + 4 * i);
    }
    S->at7 = 2;
    while (S->at9 < 3) ;                // both FIFOs are on and empty
    for (u32 i = 0; i < S->c9.rxn; i++) R32(IO + 0x188) = S->c9.rx[i];
    pm(0, S->pm0);
    R16(IO + 0x1C0) = sh16(0x1C0) & 0xC703;     // SPICNT without a chip held selected
    b32(0x210);
    b32(0x208);
    slept = S->slept;
    S->in7 = 0;
    S->at7 = 3;                         // (no store to the window after this: the request may end)
    while (R32(CTL) & S_RUN) ;          // the ARM9 still uses VRAM's banks
    return slept;
}
