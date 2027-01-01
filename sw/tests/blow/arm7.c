/* blow.nds, ARM7: samples the microphone (touchscreen controller, channel 6) at 8 kHz while the bench holds a button set to Blow, once in 12
   bits and once in 8, and lets it go (sim/pocket_ds/blow_core_test.py; docs/results/mic-blow-20261228). */
#include "../common/ds.h"
#include "../common/ipc.h"
#define SPICNT7  R16(0x040001C0)
#define SPIDATA7 R16(0x040001C2)

static u32 xfer(u32 v, u32 cnt)
{
    SPICNT7 = cnt;
    SPIDATA7 = v;
    while (SPICNT7 & 0x80)
        ;
    return SPIDATA7 & 0xFF;
}

/* a conversion as games do it: 2 MHz, the control byte, two more; 8-bit mode's low 4 bits are 0 */
static u32 mic(u32 ctl)
{
    xfer(ctl, 0x8A01);
    u32 h = xfer(0, 0x8A01), l = xfer(0, 0x8201);
    return ((h & 0x7F) << 5 | l >> 3);
}

static u32 now(void)
{
    u32 h, l;
    do {
        h = TM_CNT_L(1);
        l = TM_CNT_L(0);
    } while (h != TM_CNT_L(1));
    return h << 16 | l;
}

#define PERIOD 4189u     /* 8,000 Hz */

/* r: silent answers before the noise, noise answers, those more than 1/8 of the range from both limits, those the same as the one before,
   changes of side, and silent answers right after it (up to 64) */
static void listen(volatile u32 *r, u32 ctl)
{
    u32 v, last = 0x800, next = now(), n = 0, quiet = 0, mid = 0, same = 0, side = 0, after = 0;
    while (after < 64) {
        while ((int)(now() - next) < 0)
            ;
        next += PERIOD;
        v = mic(ctl);
        if (v == 0x800) {
            if (n)
                after++;
            else if (++quiet > 24000)
                return;
        } else {
            if (after)                                /* (silence inside the noise) */
                mid += 1000;
            after = 0;
            n++;
            mid += v >= 0x200 && v < 0xE00;
            same += v == last;
            side += ((v ^ last) >> 11) & (n > 1);
        }
        last = v;
    }
    r[0] = quiet;
    r[1] = n;
    r[2] = mid;
    r[3] = same;
    r[4] = side;
    r[5] = after;
}

int main(void)
{
    MB->cmd = 0;
    MB->ack = 0;
    TM_CNT_L(0) = 0;
    TM_CNT_L(1) = 0;
    TM_CNT_H(1) = TM_ENABLE | TM_CASCADE;
    TM_CNT_H(0) = TM_ENABLE;
    IPCSYNC = A7_READY << 8;
    while (MB->cmd == 0)
        ;
    listen(&MB->val[0], 0xE4);
    listen(&MB->val[6], 0xEC);
    MB->ack = MB->cmd;
    for (;;)
        ;
}
