/* sndload.nds, ARM9: what the ARM9 and the DMA do to 16 channels sounding out of main RAM (sndload/arm7.c), and the channels to them:
   for no sound, timer 512 and timer 128, each of KINDS for about a frame, its time in system cycles x 100 (an STM or LDM of 8
   words, a DMA unit). A palette write of 0x100 + 16 * mode + kind marks each part's start for sim/pocket_ds/snd_load.svh, which
   counts the sound steps that start late, their longest time and the longest wait of a fetch. MPU as unitmem's. */
#include "../common/con.h"
#include "../common/results.h"
#include "../common/ipc.h"
#define BUF    0x02200000u
#define VRAM_D 0x06860000u
#define K __attribute__((target("arm"), noinline, aligned(32)))
#define KINDS 6
#define MARK(v) (R16(0x050003FE) = (u16)(v))

static void mpu_setup(void)
{
    static const u32 reg[8] = {
        0x04000033,   /* 0: I/O, VRAM, palette, OAM: 64 MiB, uncached */
        0x0200002B,   /* 1: main RAM 4 MiB: cached, write buffer */
        0x0B00001B,   /* 2: DTCM area 16 KiB */
        0xFFFF001D,   /* 3: BIOS 32 KiB, I-cached */
        0x00000031,   /* 4: ITCM mirror, 0..32 MiB */
        0x023E0021,   /* 5: the mailbox, the results: 128 KiB, uncached */
        0x0220001F,   /* 6: BUF, 64 KiB: uncached, write buffer */
        0,
    };
    for (int i = 0; i < 8; i++) {
        u32 v = reg[i];
        switch (i) {
        case 0: __asm__ volatile("mcr p15, 0, %0, c6, c0, 0" :: "r"(v)); break;
        case 1: __asm__ volatile("mcr p15, 0, %0, c6, c1, 0" :: "r"(v)); break;
        case 2: __asm__ volatile("mcr p15, 0, %0, c6, c2, 0" :: "r"(v)); break;
        case 3: __asm__ volatile("mcr p15, 0, %0, c6, c3, 0" :: "r"(v)); break;
        case 4: __asm__ volatile("mcr p15, 0, %0, c6, c4, 0" :: "r"(v)); break;
        case 5: __asm__ volatile("mcr p15, 0, %0, c6, c5, 0" :: "r"(v)); break;
        case 6: __asm__ volatile("mcr p15, 0, %0, c6, c6, 0" :: "r"(v)); break;
        case 7: __asm__ volatile("mcr p15, 0, %0, c6, c7, 0" :: "r"(v)); break;
        }
    }
    __asm__ volatile("mcr p15, 0, %0, c2, c0, 0" :: "r"(0x02));        /* D-cacheable: region 1 */
    __asm__ volatile("mcr p15, 0, %0, c2, c0, 1" :: "r"(0x0A));        /* I-cacheable: regions 1, 3 */
    __asm__ volatile("mcr p15, 0, %0, c3, c0, 0" :: "r"(0x42));        /* write buffer: regions 1, 6 */
    __asm__ volatile("mcr p15, 0, %0, c5, c0, 2" :: "r"(0x03336333));  /* data: rw rw rw ro rw rw */
    __asm__ volatile("mcr p15, 0, %0, c5, c0, 3" :: "r"(0x00036330));
    __asm__ volatile("mcr p15, 0, %0, c7, c5, 0" :: "r"(0));
    __asm__ volatile("mcr p15, 0, %0, c7, c6, 0" :: "r"(0));
    u32 c;
    __asm__ volatile("mrc p15, 0, %0, c1, c0, 0" : "=r"(c));
    c |= (1u << 0) | (1u << 2) | (1u << 12) | (1u << 14);
    __asm__ volatile("mcr p15, 0, %0, c1, c0, 0" :: "r"(c));
}

K static void k_stm(u32 b, u32 it)
{
    __asm__ volatile("mov r1, %0\nmov r2, %1\n1:\nadd r12, r1, r2, lsl #9\n.rept 16\nstmia r12!, {r0, r3-r6, r8-r10}\n.endr\nsubs r2, r2, #1\nbpl 1b\n"
                     :: "r"(b), "r"(it - 1) : "r1", "r2", "r12", "cc", "memory");
}
K static void k_ldm(u32 b, u32 it)
{
    __asm__ volatile("mov r1, %0\nmov r2, %1\n1:\nadd r12, r1, r2, lsl #9\n.rept 16\nldmia r12!, {r0, r3-r6, r8-r10}\n.endr\nsubs r2, r2, #1\nbpl 1b\n"
                     :: "r"(b), "r"(it - 1) : "r0", "r1", "r2", "r3", "r4", "r5", "r6", "r8", "r9", "r10", "r12", "cc", "memory");
}
static void tm_go(void) { TM_CNT_H(0) = 0; TM_CNT_H(1) = 0; TM_CNT_L(0) = 0; TM_CNT_L(1) = 0; TM_CNT_H(1) = TM_ENABLE | TM_CASCADE; TM_CNT_H(0) = TM_ENABLE; }
static u32 tm_get(void) { TM_CNT_H(0) = 0; return (u32)TM_CNT_L(1) << 16 | TM_CNT_L(0); }
static void dma3(u32 s, u32 d, u32 ctl) { DMA_SAD(3) = s; DMA_DAD(3) = d; DMA_CNT(3) = ctl | DMA_ENABLE; while (DMA_CNT(3) & DMA_ENABLE) ; }

static u32 part(u32 k)
{
    u32 n = 0;
    tm_go();
    if (k == 0) { for (u32 r = 0; r < 4; r++) k_stm(BUF, 128); n = 4 * 128 * 16; }                      /* 8,192 STMs over 64 KiB */
    else if (k == 1) { for (u32 r = 0; r < 12; r++) dma3(0x040000ECu, BUF, DMA_SRC_FIX | DMA_32BIT | 8192); n = 12 * 8192; }
    else if (k == 2) { for (u32 r = 0; r < 8; r++) dma3(VRAM_D, BUF, DMA_32BIT | 8192); n = 8 * 8192; }
    else if (k == 3) { for (u32 r = 0; r < 8; r++) dma3(BUF, VRAM_D, 16384); n = 8 * 16384; }
    else if (k == 4) { for (u32 r = 0; r < 4; r++) k_ldm(VRAM_D, 128); n = 4 * 128 * 16; }
    else { while (TM_CNT_L(1) < 5) { } return 0; }                                /* the ARM9 in its caches: sound and the ARM7 alone */
    return tm_get() * 100 / n;
}

int main(void)
{
    static const char *const nm[3][5] = { { "STM8", "FILL32", "VRAM32", "TOVR16", "LDM8V" }, { "STM8 512", "FILL32 512", "VRAM32 512", "TOVR16 512", "LDM8V 512" },
                                          { "STM8 128", "FILL32 128", "VRAM32 128", "TOVR16 128", "LDM8V 128" } };
    con_init();
    VRAMCNT(3) = 0x80;                                           /* bank D: LCDC */
    a7_wait_ready();
    mpu_setup();
    res_begin("SNDLOAD", 18);
    DMA_FILL(3) = 0x12345678;
    u32 bad = 0;
    for (u32 s = 0; s < 3; s++)
    {
        IPCSYNC = s << 8; while (s && MB->ack != s) ;
        wait_vblank(); wait_vblank();
        for (u32 k = 0; k < KINDS; k++) { MARK(0x100 + 16 * s + k); u32 t = part(k); MARK(0); if (k < 5) res_record(5 * s + k, nm[s][k], t, 1); }
        for (u32 i = 0; i < 16384; i++) R32(BUF + 4 * i) = i * 0x9E3779B1u + s;                          /* word stores, read back */
        for (u32 i = 0; i < 16384; i++) if (R32(BUF + 4 * i) != i * 0x9E3779B1u + s) bad++;
    }
    MARK(0x1FF);
    res_check(15, "WRONG", bad, 0);
    res_check(16, "ARM7 WRONG", MB->val[1], 0);
    res_record(17, "ARM7 ROUNDS", MB->val[2], MB->val[2] > 100);
    res_finish();
    for (;;) ;
}
