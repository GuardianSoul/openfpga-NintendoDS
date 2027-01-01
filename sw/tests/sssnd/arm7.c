/* sssnd.nds, ARM7: sound channels that must keep their places against the timers through a save state and its load
   (docs/state-import.md, "The sound channels' places"). In step from the start:
     4  PCM16, a loop of 1,920 samples at a sample a step: a game's stream
     5  IMA-ADPCM, a loop of 6,000 samples from sample 256 on, half a sample a step
     6  PCM8, a one-shot of 400,000 samples, half a sample a step
     8  a square wave: no place
     1  PCM16, a loop of 512 samples, and capture 0 beside it
   Timer 1 counts the steps, 970 a round; each round writes its number to 0x02310000. */
#include "../common/ds.h"
#include "../common/ipc.h"
#define CH(n, o) (0x04000400u + 16u * (n) + (o))
static void ch(u32 n, u32 src, u32 tmr, u32 pnt, u32 len, u32 cnt)
{
    R32(CH(n, 4)) = src; R16(CH(n, 8)) = (u16)-tmr; R16(CH(n, 10)) = pnt; R32(CH(n, 12)) = len; R32(CH(n, 0)) = cnt;
}

int main(void)
{
    volatile u32 *mark = (volatile u32 *)0x02310000;
    __asm__ volatile("msr cpsr_c, #0x9F");                           /* FIQ on, so that the save program can come in */
    R16(0x04000304) = 1;
    R16(0x04000504) = 0x200;
    for (u32 i = 0; i < 0x4000; i++) R32(0x02320000u + 4 * i) = i * 0x00030005u & 0x07FF07FFu;
    *mark = 0;
    R16(0x04000500) = 0;                                             /* all held until the timer starts */
    ch(4, 0x02320000, 512, 0, 960, 0xA840007F);
    ch(5, 0x02324000, 1024, 32, 718, 0xC840007F);
    ch(6, 0x02200000, 1024, 0, 100000, 0x9040007F);
    ch(8, 0, 1024, 0, 0, 0xE3400040);
    R32(0x04000510) = 0x02328000; R16(0x04000514) = 256; R16(0x04000508) = 0x80;
    ch(1, 0x0232C000, 512, 0, 256, 0xA840007F);
    R32(0x04000104) = 0;
    R16(0x04000104) = (u16)-970;
    R16(0x04000500) = 0x807F; R16(0x04000106) = 0xC3;
    IPCSYNC = A7_READY << 8;
    for (u32 n = 1;;)
        if (R32(0x04000214) & 0x10) { R32(0x04000214) = 0x10; *mark = n++; }
}
