/* pwroff.nds, ARM7: switches the DS off as Nintendo's firmware does, bit 6 of the power manager's register 0 over SPI.
   Before that it changes the firmware's user settings as the firmware does (WREN, PW, status until not busy), in bytes no
   software reads, and tries a write below them that must not happen (core_top_ds FW_WR, ds-rules R404). */
#include "../common/ds.h"
#include "../common/ipc.h"

#define SPICNT7  R16(0x040001C0)
#define SPIDATA7 R16(0x040001C2)

static void pm_write(u32 reg, u32 v)
{
    while (SPICNT7 & 0x80)
        ;
    SPICNT7 = 0x8802;                 /* on, device 0, chip select held, 1 MHz */
    SPIDATA7 = reg;
    while (SPICNT7 & 0x80)
        ;
    SPICNT7 = 0x8002;                 /* the last byte releases it */
    SPIDATA7 = v;
    while (SPICNT7 & 0x80)
        ;
}

static u32 fl(u32 v, int hold)
{
    SPICNT7 = hold ? 0x8900 : 0x8100;       /* device 1, 4 MHz */
    SPIDATA7 = v;
    while (SPICNT7 & 0x80)
        ;
    return SPIDATA7 & 0xFF;
}

static void fl_cmd(u32 c, u32 a)
{
    fl(c, 1);
    fl(a >> 16, 1);
    fl(a >> 8 & 0xFF, 1);
    fl(a & 0xFF, 1);
}

static u32 fl_word(u32 a)
{
    u32 v = 0;
    fl_cmd(0x03, a);
    for (int i = 0; i < 4; i++)
        v |= fl(0, i < 3) << 8 * i;
    return v;
}

/* 1 if the status register showed the write enable before and busy after */
static u32 fl_write(u32 a, u32 v)
{
    u32 s, ok;
    fl(0x06, 0);
    fl(0x05, 1);
    ok = fl(0, 0) == 2;
    fl_cmd(0x0A, a);
    for (int i = 0; i < 4; i++)
        fl(v >> 8 * i & 0xFF, i < 3);
    fl(0x05, 1);
    s = fl(0, 1);
    ok &= s & 1;
    while (s & 1)
        s = fl(0, 1);
    fl(0, 0);
    return ok && !(s & 2);
}

#define SET_A 0x3FFE0u
#define WIFI_A 0x3FAF0u

/* the ARM7's RAM from this program's end to the stack: the boot program leaves it 0 (boot7.s), each switch-off below leaves it full */
extern u32 __end[];
#define WRAM_TOP ((volatile u32 *)0x0380FC00)

static u32 wram_left(void)
{
    u32 n = 0;
    for (volatile u32 *p = __end; p < WRAM_TOP; p++)
        n |= *p;
    return n;
}

int main(void)
{
    u32 wl = wram_left() != 0;
    MB->cmd = 0;
    MB->ack = 0;
    MB->val[0] = fl_word(SET_A);            /* what the last start wrote */
    /* what the last start left */
    MB->val[1] = (TM_CNT_H(1) != 0) << 0 | (DMA_CNT(2) != 0) << 1 | (IE != 0) << 2 | (R16(0x04000132) != 0) << 3 |
                 (R32(0x04000400) != 0) << 4 | (R32(0x040004F0) != 0) << 5 | wl << 8;
    IPCSYNC = A7_READY << 8;
    u32 c;
    while ((c = MB->cmd) == 0)
        ;
    MB->ack = c;
    /* sound on and a timer running when the DS goes off */
    R16(0x04000304) = 1;
    R16(0x04000500) = 0x807F;
    TM_CNT_L(1) = 0x1234;
    TM_CNT_H(1) = TM_ENABLE;
    DMA_CNT(2) = 0x1234;
    R16(0x04000132) = 0x4002;
    R32(0x04000400) = 0x0040007F;
    R32(0x040004F0) = 0x00400033;
    IE = 1u << 3;
    for (volatile u32 i = 0; i < c * 3000; i++)
        ;
    /* the settings' word tells the next start: bit 9 the status bits as they should be, bit 8 the word below untouched */
    u32 w = fl_word(WIFI_A), ok = fl_write(WIFI_A, ~w) << 9;
    ok |= (fl_word(WIFI_A) == w) << 8;
    fl_write(SET_A, 0x5E770000 | ok | c);
    for (volatile u32 *p = __end; p < WRAM_TOP; p++)
        *p = 0xA5A5A5A5;
    pm_write(0, 0x4C);
    for (;;)
        ;
}
