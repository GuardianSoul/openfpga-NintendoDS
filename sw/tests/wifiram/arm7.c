/* wifiram.nds, ARM7: the WiFi RAM through its two data ports, as DS Download Play tests it before it starts
   (docs/wifi.md): W_TXBufDataWrite (0x070) writes at W_TXBufWriteAddr (0x068), W_RXBufDataRead (0x060) reads at
   W_RXBufReadAddr (0x058); each access steps the address by a halfword. No radio. */
#include "../common/ds.h"
#include "../common/ipc.h"

#define W(a)    R16(0x04800000 + (a))
#define WRAM(i) R16(0x04804000 + 2 * (i))       /* halfword i of 4096 */

static u32 pat(u32 i) { return (i * 0x6D2B + 0x1357) & 0xFFFF; }

int main(void)
{
    u32 bad;
    MB->ack = 0;
    while ((IPCSYNC & 0xF) != 9)
        ;
    R16(0x04000304) |= 2;                       /* POWCNT2: WiFi on */
    R16(0x04000206) = 0x30;                     /* its wait states, as games set them */
    W(0x036) = 0;                               /* W_PowerUS: clock on */
    W(0x050) = 0x4000;                          /* the receive buffer: the whole RAM */
    W(0x052) = 0x6000;
    W(0x062) = 0x5000;                          /* no receive gap in the way, no transmit gap */
    W(0x074) = 0;
    W(0x076) = 0;
    for (int i = 0; i < 4096; i++)
        WRAM(i) = 0xA5A5;

    /* 0: 32 halfwords from the RAM's start */
    W(0x068) = 0x4000;
    for (int i = 0; i < 32; i++) W(0x070) = pat(i);
    bad = 0;
    for (int i = 0; i < 32; i++) bad += WRAM(i) != pat(i);
    MB->val[0] = bad;

    /* 1: 123 halfwords from an odd halfword (Download Play's block), 2: their neighbors are untouched */
    W(0x068) = 0x40F6;
    for (int i = 0; i < 123; i++) W(0x070) = pat(i + 500);
    bad = 0;
    for (int i = 0; i < 123; i++) bad += WRAM(0x7B + i) != pat(i + 500);
    MB->val[1] = bad;
    MB->val[2] = (WRAM(0x7A) != 0xA5A5) + (WRAM(0x7B + 123) != 0xA5A5) * 2 + (WRAM(32) != 0xA5A5) * 4;

    /* 3: the read port, from an odd and from an even halfword */
    bad = 0;
    W(0x058) = 0x40F6;
    for (int i = 0; i < 123; i++) bad += W(0x060) != pat(i + 500);
    W(0x058) = 0x4004;
    for (int i = 2; i < 32; i++) bad += W(0x060) != pat(i);
    MB->val[3] = bad;

    /* 4: the whole RAM written through the port and read directly, 5: read through the port, past the end to the start */
    W(0x068) = 0x4000;
    for (int i = 0; i < 4096; i++) W(0x070) = pat(i + 9);
    bad = 0;
    for (int i = 0; i < 4096; i++) bad += WRAM(i) != pat(i + 9);
    MB->val[4] = bad;
    W(0x058) = 0x5F00;
    bad = 0;
    for (int i = 0; i < 256; i++) bad += W(0x060) != pat(((0xF80 + i) & 4095) + 9);
    MB->val[5] = bad;

    /* 6: direct writes, seen by the read port */
    WRAM(100) = 0x1234;
    WRAM(101) = 0xFEDC;
    W(0x058) = 0x4000 + 200;
    MB->val[6] = W(0x060);
    MB->val[6] = MB->val[6] << 16 | W(0x060);

    /* 7: the baseband registers next door still hold their own value */
    W(0x15A) = 0x5A;
    W(0x158) = 0x5013;
    for (int i = 0; i < 1000 && (W(0x15E) & 1); i++)
        ;
    W(0x15A) = 0;
    W(0x158) = 0x6013;
    for (int i = 0; i < 1000 && (W(0x15E) & 1); i++)
        ;
    MB->val[7] = W(0x15C) & 0xFF;

    MB->ack = 0x7D;
    for (;;)
        ;
}
