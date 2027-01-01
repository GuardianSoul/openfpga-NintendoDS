#!/bin/bash
# quiet_test.sh [-DSS_WFI_MUT]: ss9.c's quiet() by itself, on registers in a table: which frames a save takes
cd "$(dirname "$0")" || exit 1; t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
python3 - > $t/q.h <<'P'
s = open('ss9.c').read(); i = s.index('static u32 quiet('); print(s[i:s.index('\n}\n', i) + 3])
P
cat > $t/t.c <<'C'
#include <stdio.h>
#include <string.h>
typedef unsigned u32;
enum { IO = 0x04000000 };
static struct { u32 dma[4], aux, gx, np, cap, op, busy; } H, H0;
static u32 rd(u32 a)
{
    for (int i = 0; i < 4; i++) if (a == IO + 0xB8 + 12u * i) return H.dma[i];
    if (a == IO + 0x1A0) return H.aux;
    if (a == IO + 0x604) return H.np;
    if (a == IO + 0x64) return H.cap;
    if (a == 0x02001234 - 4) return H.op;
    printf("FAIL: a read of %08X\n", a); return 0;
}
#define R32(a) rd(a)
#define R16(a) (rd(a) & 0xFFFF)
static const u32 cfg[4] = { 0, 0, 150, 30 };
static struct { u32 quiet7; struct { u32 pc; } r9; } SS = { 3, { 0x02001234 } };
#define S (&SS)
static u32 blk; static u32 card9(u32 rom) { return !(rom && blk); }   // (blk: a block of the card under way)
static u32 gx_idle(void) { return !H.busy; }
#include "q.h"
static int bad; static u32 STK;
static void t(const char* n, u32 slept, u32 f, u32 want) { u32 g = quiet(slept, f, STK); if (g != want) { bad++; printf("FAIL: %s, frame %u: %u, not %u\n", n, f, g, want); } H = H0; }
int main(void)
{
    H0.op = 0xEE070F90; H = H0;                 // MCR p15, 0, r0, c7, c0, 4
    t("behind a wait", 0, 151, 1); t("behind a wait", 0, 180, 1); t("behind a wait", 0, 181, 1);
    H.op = 0xEE073F90; t("the wait with r3", 0, 151, 1);
    H.op = 0xEE070F9A; t("another CP15 write", 0, 151, 0);
    H.op = 0xE1A00000; t("elsewhere", 0, 151, 0); H.op = 0xE1A00000; t("elsewhere", 0, 180, 0); H.op = 0xE1A00000; t("elsewhere", 0, 181, 1);
    H.op = 0xE1A00000; t("elsewhere, the DS asleep", 1, 5, 1);
    blk = 1; t("a block under way", 1, 160, 0); STK = 0x80; t("a block not begun", 1, 160, 1); blk = 0; STK = 0;
    for (int c = 0; c < 4; c++)
    {
        H.dma[c] = 0xBC400070; t("a list DMA on", 0, 160, 0); H.dma[c] = 0xBC400070; t("a list DMA on", 0, 181, 1); H.dma[c] = 0xFC400070; t("the same with its IRQ", 0, 160, 0);
        H.dma[c] = 0x3C400070; t("a list DMA done", 0, 160, 1); H.dma[c] = 0x96600008; t("an HBlank DMA", 0, 160, 1); H.dma[c] = 0xAF000001; t("a card DMA", 0, 160, 1);
    }
    H.busy = 1; t("the engine busy", 0, 160, 0); H.np = 3; t("polygons", 0, 160, 0); H.aux = 0x40; t("the save chip held", 0, 160, 0); H.cap = 1u << 31; t("a capture", 0, 160, 0);
    SS.quiet7 = 1; t("the ARM7 busy", 0, 160, 0);
    puts(bad ? "quiet: FAIL" : "quiet: PASS"); return bad != 0;
}
C
gcc -O1 -w "$@" -I$t $t/t.c -o $t/t && $t/t
