/* sndload.nds, ARM7: 16 looping PCM16 channels out of main RAM, started as the ARM9 asks through IPCSYNC (0: none; 1: timer 512,
   a sample a channel a step; 2: timer 128, four), and its own loads and stores in main RAM all the time beside them.
   MB->val[1]: words read wrong; val[2]: rounds. */
#include "../common/ds.h"
#include "../common/ipc.h"
#define CH(n, o) (0x04000400u + 16u * (n) + (o))
extern char _start[];

int main(void)
{
    volatile u32 *m = (volatile u32 *)0x02300000;
    MB->val[0] = (u32)_start; MB->val[1] = 0; MB->val[2] = 0;
    R16(0x04000304) = 1;                                             /* POWCNT2: sound on */
    R16(0x04000504) = 0x200;
    for (u32 c = 0; c < 16; c++) for (u32 i = 0; i < 1024; i++) R32(0x02310000u + 0x1000u * c + 4 * i) = (c * 0x01010101u + i * 0x00030005u) & 0x0FFF0FFFu;
    IPCSYNC = A7_READY << 8;
    u32 now = 0;
    for (u32 r = 1;; r++)
    {
        u32 want = IPCSYNC & 0xF;
        if (want != now)
        {
            for (u32 c = 0; c < 16; c++) R32(CH(c, 0)) = 0;
            R16(0x04000500) = want ? 0x807F : 0;
            for (u32 c = 0; want && c < 16; c++)
            {
                R32(CH(c, 4)) = 0x02310000u + 0x1000u * c; R16(CH(c, 8)) = (u16)-(want == 1 ? 512 : 128); R16(CH(c, 10)) = 0; R32(CH(c, 12)) = 1024;
                R32(CH(c, 0)) = 0xA8000000u | (8u * c) << 16 | 0x40;         /* PCM16, loop, start */
            }
            now = want; MB->ack = want;
        }
        for (u32 i = 0; i < 64; i++) m[i] = r * 0x01000193u + i;
        for (u32 i = 0; i < 64; i++) if (m[i] != r * 0x01000193u + i) MB->val[1]++;
        MB->val[2] = r;
    }
}
