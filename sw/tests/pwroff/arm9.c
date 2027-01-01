/* pwroff.nds, ARM9: the DS switched off twice and started again (core_top_ds PWR_RESTART). The save chip's byte 0x200
   counts the starts. The first start writes a save and has the ARM7 switch the DS off; the second checks it, writes more
   and is switched off in the middle of card reads; the third checks everything and gives the verdict. Each start leaves
   timers, a repeating DMA, interrupts, the palette and marks in main RAM and VRAM behind: the next one must not see them.
   On a DS (and in melonDS) the first switch-off is the end. */
#include "../common/con.h"
#include "../common/results.h"
#include "../common/ipc.h"
#include "../cart/card.h"

static u32 buf[128];
static u8 sb[16];

static u32 spi_xfer(u32 v, int hold)
{
    AUXSPICNT = 0xA000 | (hold ? 0x40 : 0);
    AUXSPIDATA = (u16)v;
    while (AUXSPICNT & 0x80)
        ;
    return AUXSPIDATA & 0xFF;
}

static void save_cmd(u32 c, u32 a, u8 *d, int n, int wr)
{
    if (wr) {
        spi_xfer(0x06, 0);
        AUXSPICNT = 0x8000;
    }
    spi_xfer(c, 1);
    spi_xfer(a >> 8, 1);
    spi_xfer(a & 0xFF, 1);
    for (int i = 0; i < n; i++) {
        u32 v = spi_xfer(wr ? d[i] : 0, i < n - 1);
        if (!wr)
            d[i] = v;
    }
    AUXSPICNT = 0x8000;
}

static u32 save_has(u32 a, u32 base)          /* 16: the pattern; base 0x100: blank */
{
    u32 n = 0;
    save_cmd(0x03, a, sb, 16, 0);
    for (int i = 0; i < 16; i++)
        n += sb[i] == (base == 0x100 ? 0xFF : (u8)(base + 7 * i));
    return n;
}

static void save_put(u32 a, u32 base)
{
    for (int i = 0; i < 16; i++)
        sb[i] = (u8)(base + 7 * i);
    save_cmd(0x02, a, sb, 16, 1);
}

#define MARK9 R32(0x02300000)

int main(void)
{
    /* what the last start left: read before anything is set */
    u32 left = 0;
    left |= (TM_CNT_H(0) != 0 || TM_CNT_H(3) != 0) << 0;
    left |= (DMA_CNT(3) != 0) << 1;
    left |= (IE != 0) << 2;
    left |= (MARK9 != 0) << 3;
    R8(0x04000240) = 0x80;                    /* VRAM A: LCDC */
    left |= (R32(0x06810000) != 0) << 4;
    left |= (R32(0x04000280) != 0) << 5;      /* DIVCNT */
    left |= (R16(0x04000132) != 0) << 6;      /* KEYCNT */
    left |= (R32(0x040000B0) != 0 || R32(0x040000D8) != 0 || R32(0x040000EC) != 0) << 7;  /* DMA addresses, a fill word */

    int a7 = a7_wait_ready();
    EXMEMCNT &= ~0x0800;
    u8 k = 0;
    save_cmd(0x03, 0x200, &k, 1, 0);
    u32 n = k == 0xFF ? 0 : k;
    left |= MB->val[1] << 8;                  /* the ARM7's own (arm7.c); bit 16: its RAM not 0 */
    /* the save states' copies of BG0HOFS and the ARM7's SOUNDCNT (nds_fabric ss_keep), seen in nds_ss's save mode: a save
       state would write them into the registers */
    R8(0x04000F1C) = 8;
    left |= (R16(0x03820010) != 0) << 14 | (R16(0x03822500) != 0) << 15;
    R8(0x04000F1C) = 0;

    if (n < 2) {
        int good = left == 0 && a7;
        if (n == 0)
            good = good && save_has(0x100, 0x100) == 16;
        else
            good = good && save_has(0x100, 0x40) == 16 && save_has(0x120, 0x100) == 16 && MB->val[0] == 0x5E770301;
        if (!good)
            goto verdict;
        save_put(n ? 0x120 : 0x100, n ? 0x51 : 0x40);
        k = n + 1;
        save_cmd(0x02, 0x200, &k, 1, 1);
        MARK9 = 0xDEADBEEF;
        R32(0x06810000) = 0xDEADBEEF;
        R32(0x04000280) = 1;
        TM_CNT_L(0) = 0;
        TM_CNT_H(0) = TM_ENABLE | TM_IRQ;
        TM_CNT_H(3) = TM_ENABLE | TM_CASCADE;
        DMA_SAD(3) = (u32)buf;
        DMA_DAD(3) = 0x05000000;
        DMA_CNT(3) = DMA_ENABLE | DMA_32BIT | DMA_REPEAT | (2u << 27) | 64;
        R16(0x04000132) = 0x4001;
        R16(0x04000010) = 0x55;
        R32(0x040000B0) = 0x02000000;
        R32(0x040000EC) = 0x12345678;
        IE = IRQ_TIMER(0);
        MB->cmd = n + 1;
        for (u32 a = 0x8000;; a = a >= 0x2F000 ? 0x8000 : a + 0x1200)
            if (n)
                card_read_poll(a & ~0x1FFu, buf);
    }
verdict:
    con_init();
    res_begin("POWER OFF TEST", 9);
    res_check(0, "STARTS", n, 2);
    res_check(1, "A7READY", a7, 1);
    res_check(2, "LEFT", left, 0);
    res_check(3, "SAVE1", save_has(0x100, 0x40), 16);
    res_check(4, "SAVE2", save_has(0x120, 0x51), 16);
    res_check(5, "SVBLANK", save_has(0x140, 0x100), 16);
    card_read_poll(0x8000, buf);
    res_check(6, "ROM8000", count_equal(buf, (volatile u32 *)0x02000000), 128);
    card_read_poll(0x2F200, buf);
    res_check(7, "ROM2F200", count_pattern(buf, 0x2F200), 128);
    res_check(8, "FWSET", MB->val[0], 0x5E770302);
    res_finish();
    for (;;)
        ;
}
