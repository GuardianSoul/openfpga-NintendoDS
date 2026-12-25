/* ssdma.nds, ARM7: DMA0 at every VBlank and DMA3 at once, over and over, into the sound channels' registers (none started). */
#include "../common/ds.h"
#include "../common/ipc.h"

int main(void)
{
    MB->cmd = 0; MB->ack = 0; MB->val[1] = 0;
    POWCNT1 = 1;                                                 /* (the ARM7's POWCNT2: sound on) */
    __asm__ volatile("msr cpsr_c, #0x9F");                       /* FIQ on */
    IPCSYNC = A7_READY << 8;
    while (MB->arg[3] != 0x5AFE) ;
    u32 t = MB->arg[0], n = MB->arg[2], runs = 0, in = 0;
    while (!MB->cmd)
    {
        u32 v = VCOUNT;
        if (v < 192) in = 1;
        else if (in && v >= 200)
        {
            in = 0;
            DMA_CNT(0) = 0;
            DMA_SAD(0) = t + 256 * ((runs + 1) % n); DMA_DAD(0) = 0x04000400;
            DMA_CNT(0) = DMA_ENABLE | DMA_32BIT | 1u << 28 | 64;
        }
        DMA_SAD(3) = t + 256 * (runs % n); DMA_DAD(3) = 0x04000400;
        DMA_CNT(3) = DMA_ENABLE | DMA_32BIT | 64;
        while (DMA_CNT(3) & DMA_ENABLE) ;
        MB->val[1] = ++runs;
    }
    DMA_CNT(0) = 0;
    MB->ack = 1;
    for (;;) ;
}
