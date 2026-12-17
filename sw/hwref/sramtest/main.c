// sramtest ARM9: gives shared WRAM to the ARM7 (WRAMCNT 3), runs its store-pattern passes forever and, after each,
// takes shared WRAM back (WRAMCNT 0) and checks the pattern the ARM7 left there itself (the fabric's reads). The
// bottom screen keeps the tally; any error stays on screen. A pass the ARM7 doesn't finish in 2 s is a hang.
#include "../common/hwref.h"
#include "../common/mpu_map.h"
#include <calico.h>
#include <stdio.h>
#include "sramtest.h"
static Mailbox mb; static u32 slots[4];
static u32 request(u32 msg)
{
    u32 r;
    while (mailboxTryRecv(&mb, &r)) {}
    pxiSend(ST_CH, msg);
    u32 t = now32();
    while (!mailboxTryRecv(&mb, &r)) if (now32() - t > 2u * 33513982u) return 0;
    return r;
}
static const char* names[ST_NPAT] = { "STR  ", "STM8 ", "STRH ", "STRB ", "RAW  ", "DMA  ", "2xSTM" };
int main(void)
{
    consoleDemoInit();
    REG16(0x04000102) = 0; REG16(0x04000106) = 0; REG16(0x04000100) = 0; REG16(0x04000104) = 0;
    REG16(0x04000106) = 0x84; REG16(0x04000102) = 0x80;
    mailboxPrepare(&mb, slots, 4); pxiSetMailbox(ST_CH, &mb);
    REG8(0x04000247) = 3;                                   // shared WRAM to the ARM7
    printf("sramtest 1: ARM7 WRAM stores\n");
    u32 ptr = request(ST_PING);
    if (ptr < 0x02000000 || ptr >= 0x03000000) { printf("ARM7 missing (%08lx)\n", (unsigned long)ptr); for (;;) swiWaitForVBlank(); }
    StResult* res = (StResult*)(0x02000000 | (ptr & 0x3fffff));
    u32 a9err = 0, a9first_addr = 0, a9first_exp = 0, a9first_got = 0;
    for (u32 n = 1;; n++) {
        u32 r = request(ST_PASS | (n << 8));
        DC_InvalidateRange(res, sizeof *res);
        if (r == 0 || res->magic != ST_MAGIC || !res->done || res->pass != n) {
            printf("\x1b[20;0HPASS %lu: ARM7 hang or bad reply\n", (unsigned long)n); for (;;) swiWaitForVBlank();
        }
        // the ARM9's own read of shared WRAM
        REG8(0x04000247) = 0;
        HwUncachedMap map;                                  // calico's MPU has no region for shared WRAM
        if (!hw_uncached_begin(&map, ST_SHARED, CP15_PU_32K)) { printf("\x1b[20;0Hno MPU region for shared WRAM\n"); for (;;) swiWaitForVBlank(); }
        for (u32 i = 0; i < ST_SHARED_WORDS; i++) {
            u32 e = st_val(n, 0, 1, i), g = REG32(ST_SHARED + 4 * i);
            if (g != e && a9err++ == 0) { a9first_addr = ST_SHARED + 4 * i; a9first_exp = e; a9first_got = g; }
        }
        hw_uncached_end(&map);
        REG8(0x04000247) = 3;
        u32 total = a9err;
        for (int p = 0; p < ST_NPAT; p++) total += res->errors[p];
        printf("\x1b[2;0Hpass %lu  %s\n", (unsigned long)n, total ? "ERRORS" : "all good");
        printf("\x1b[4;0Hpattern  errors  ticks/word\n");
        for (int p = 0; p < ST_NPAT; p++)
            printf("%s  %8lu  %6lu.%02lu\n", names[p], (unsigned long)res->errors[p],
                (unsigned long)(res->ticks[p] / (res->words[p] ? res->words[p] : 1)),
                (unsigned long)(res->ticks[p] * 100 / (res->words[p] ? res->words[p] : 1) % 100));
        printf("ARM9 read %8lu\n", (unsigned long)a9err);
        for (u32 k = 0; k < res->nerr && k < ST_NERR; k++)
            printf("\x1b[%lu;0H%s %08lx exp %08lx got %08lx\n", (unsigned long)(14 + k), names[res->err[k].pat % ST_NPAT],
                (unsigned long)res->err[k].addr, (unsigned long)res->err[k].exp, (unsigned long)res->err[k].got);
        if (a9err) printf("\x1b[18;0HA9   %08lx exp %08lx got %08lx\n", (unsigned long)a9first_addr, (unsigned long)a9first_exp, (unsigned long)a9first_got);
    }
}
