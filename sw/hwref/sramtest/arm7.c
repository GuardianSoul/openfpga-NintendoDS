// sramtest ARM7: store patterns over 16 KiB of its private WRAM and all 32 KiB of shared WRAM, each read back in
// full (both regions together are 24x the ARM7 data cache, so the reads come from the memory). Own ARM7, no
// sound/touch/WiFi servers; code and data in private WRAM (wramarb's linker script).
#include <calico.h>
#include "sramtest.h"
#define R16(a) (*(volatile u16*)(a))
#define R32(a) (*(volatile u32*)(a))
static StResult out __attribute__((section(".main.d"), aligned(32)));
static u32 src[ST_SHARED_WORDS] __attribute__((section(".main.d"), aligned(32)));   // DMA source in main RAM
static u32 priv[ST_PRIV_WORDS] __attribute__((aligned(32)));
static u32 now(void)
{
    u16 h = R16(0x04000104), l = R16(0x04000100), h2 = R16(0x04000104);
    if (h != h2) { l = R16(0x04000100); h = h2; }
    return ((u32)h << 16) | l;
}
static void fail(u32 p, volatile u32* a, u32 exp, u32 got)
{
    out.errors[p]++;
    if (out.nerr < ST_NERR) { StErr* e = &out.err[out.nerr++]; e->pat = p; e->addr = (u32)a; e->exp = exp; e->got = got; }
}
static void check(u32 n, u32 p, u32 r, volatile u32* m, u32 words)
{
    for (u32 i = 0; i < words; i++) { u32 e = st_val(n, p, r, i), g = m[i]; if (g != e) fail(p, &m[i], e, g); }
}
// eight words a STM, back to back
__attribute__((target("arm"), noinline))
static void stm8(volatile u32* m, u32 words, u32 n, u32 p, u32 r, u32 base)
{
    for (u32 i = 0; i < words; i += 8) {
        u32 j = base + i;
        register u32 a0 __asm__("r4") = st_val(n, p, r, j), a1 __asm__("r5") = st_val(n, p, r, j + 1);
        register u32 a2 __asm__("r6") = st_val(n, p, r, j + 2), a3 __asm__("r7") = st_val(n, p, r, j + 3);
        register u32 a4 __asm__("r8") = st_val(n, p, r, j + 4), a5 __asm__("r9") = st_val(n, p, r, j + 5);
        register u32 a6 __asm__("r10") = st_val(n, p, r, j + 6), a7 __asm__("r11") = st_val(n, p, r, j + 7);
        __asm__ volatile("stmia %0, {r4-r11}" :: "r"(&m[i]), "r"(a0), "r"(a1), "r"(a2), "r"(a3), "r"(a4), "r"(a5), "r"(a6), "r"(a7) : "memory");
    }
}
static void pattern(u32 n, u32 p, u32 r, volatile u32* m, u32 words)
{
    u32 t = now();
    switch (p) {
    case 0:                                              // STR, ascending
        for (u32 i = 0; i < words; i++) m[i] = st_val(n, p, r, i);
        break;
    case 1:                                              // STM of 8 words
        stm8(m, words, n, p, r, 0);
        break;
    case 2:                                              // STRH, high half first, descending
        for (u32 i = words; i-- > 0;) {
            u32 v = st_val(n, p, r, i);
            ((volatile u16*)&m[i])[1] = v >> 16; ((volatile u16*)&m[i])[0] = v;
        }
        break;
    case 3:                                              // STRB, odd bytes first, a stride of 97 words
        for (u32 k = 0, i = 0; k < words; k++, i = (i + 97) % words) {
            u32 v = st_val(n, p, r, i); volatile u8* b = (volatile u8*)&m[i];
            b[1] = v >> 8; b[3] = v >> 24; b[0] = v; b[2] = v >> 16;
        }
        break;
    case 4:                                              // each store read back at once, and the one 64 words before
        for (u32 i = 0; i < words; i++) {
            u32 v = st_val(n, p, r, i); m[i] = v;
            u32 g = m[i]; if (g != v) fail(p, &m[i], v, g);
            if (i >= 64) { u32 e = st_val(n, p, r, i - 64), g2 = m[i - 64]; if (g2 != e) fail(p, &m[i - 64], e, g2); }
        }
        break;
    case 5:                                              // DMA3 from main RAM (the fabric's writes)
        for (u32 i = 0; i < words; i++) src[i] = st_val(n, p, r, i);
        R32(0x040000D4) = (u32)src; R32(0x040000D8) = (u32)m;
        R32(0x040000DC) = words | 0x84000000u;           // 32-bit, immediate, enable
        while (R32(0x040000DC) & 0x80000000u) {}
        break;
    case 6:                                              // STM bursts into both regions alternately (two streams)
        break;                                           // (pass() runs it)
    }
    out.ticks[p] += now() - t; out.words[p] += words;
}
static void pass(u32 n)
{
    volatile u32* sh = (volatile u32*)ST_SHARED;
    for (u32 p = 0; p < 6; p++) {
        pattern(n, p, 0, priv, ST_PRIV_WORDS); pattern(n, p, 1, sh, ST_SHARED_WORDS);
        check(n, p, 0, priv, ST_PRIV_WORDS); check(n, p, 1, sh, ST_SHARED_WORDS);
    }
    // 6: interleaved STM8 bursts, private then shared, block by block
    u32 t = now();
    for (u32 i = 0; i < ST_PRIV_WORDS; i += 8) { stm8(priv + i, 8, n, 6, 0, i); stm8(sh + i, 8, n, 6, 1, i); }
    out.ticks[6] += now() - t; out.words[6] += 2 * ST_PRIV_WORDS;
    for (u32 i = 0; i < ST_PRIV_WORDS; i += 8)
        for (u32 k = 0; k < 8; k++) {
            u32 e0 = st_val(n, 6, 0, i + k), g0 = priv[i + k], e1 = st_val(n, 6, 1, i + k), g1 = sh[i + k];
            if (g0 != e0) fail(6, &priv[i + k], e0, g0);
            if (g1 != e1) fail(6, &sh[i + k], e1, g1);
        }
    // leave pattern 0 of this pass in shared WRAM for the ARM9's own check
    for (u32 i = 0; i < ST_SHARED_WORDS; i++) sh[i] = st_val(n, 0, 1, i);
}
int main(void)
{
    envReadNvramSettings(); keypadStartExtServer();
    lcdSetIrqMask(DISPSTAT_IE_ALL, DISPSTAT_IE_VBLANK); irqEnable(IRQ_VBLANK);
    pmInit();
    R16(0x04000102) = 0; R16(0x04000106) = 0; R16(0x04000100) = 0; R16(0x04000104) = 0;
    R16(0x04000106) = 0x84; R16(0x04000102) = 0x80;
    static u32 slots[4]; static Mailbox mb;
    mailboxPrepare(&mb, slots, 4); pxiSetMailbox(ST_CH, &mb);
    out.magic = ST_MAGIC; out.priv_addr = (u32)priv;
    while (pmMainLoop()) {
        u32 msg;
        while (mailboxTryRecv(&mb, &msg)) {
            if ((msg & 255) == ST_PASS) {
                ArmIrqState st = armIrqLockByPsr();
                out.done = 0; out.pass = msg >> 8; pass(msg >> 8); out.done = 1;
                armIrqUnlockByPsr(st);
            }
            pxiSend(ST_CH, (u32)&out);
        }
        threadIrqWait(true, IRQ_VBLANK);
    }
    return 0;
}
