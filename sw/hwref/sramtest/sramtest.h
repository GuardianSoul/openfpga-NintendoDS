// sramtest: the ARM7's WRAM under store bursts (docs/results/arm7-sram-stream-20261201.md). On the Pocket core
// both ARM7 WRAM and shared WRAM live in the external SRAM, so this qualifies nds_sram's write sequence; on a DS it
// must pass too (the test's own check).
#pragma once
#define ST_CH PxiChannel_User0
#define ST_MAGIC 0x53524d31u      // "SRM1"
#define ST_PING 0
#define ST_PASS 1                 // arg: pass number
#define ST_NPAT 7
#define ST_NERR 4
#define ST_PRIV_WORDS 4096        // 16 KiB of ARM7 WRAM
#define ST_SHARED 0x03000000u     // 32 KiB shared WRAM (WRAMCNT 3: all to the ARM7)
#define ST_SHARED_WORDS 8192

typedef struct {
    unsigned pat, addr, exp, got;
} StErr;

typedef struct __attribute__((aligned(32))) {
    unsigned magic, pass, priv_addr, done;
    unsigned errors[ST_NPAT];     // per pattern, both regions
    unsigned ticks[ST_NPAT];      // TM0+TM1 ticks (33.5 MHz) of the stores, both regions
    unsigned words[ST_NPAT];      // words written (for ticks per word)
    unsigned nerr;
    StErr err[ST_NERR];
} StResult;

// the word pattern p writes at word i of a region in pass n (the ARM9 checks shared WRAM against pattern 0)
static inline unsigned st_val(unsigned n, unsigned p, unsigned region, unsigned i)
{
    unsigned x = (i + 1) * 0x9E3779B1u ^ (n * 0x85EBCA77u) ^ (p * 0xC2B2AE3Du) ^ (region * 0x27D4EB2Fu);
    x ^= x >> 15; x *= 0x2C1B3C6Du; x ^= x >> 12;
    return x;
}
