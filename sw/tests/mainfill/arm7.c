/* mainfill.nds, ARM7: reads and writes its own words of main RAM all the time (0x02300000, 64 words), beside the ARM9's DMAs.
   MB->val[1]: words read wrong; val[2]: rounds. */
#include "../common/ds.h"
#include "../common/ipc.h"

extern char _start[];

int main(void)
{
    volatile u32 *m = (volatile u32 *)0x02300000;
    MB->cmd = 0; MB->ack = 0; MB->val[0] = (u32)_start; MB->val[1] = 0; MB->val[2] = 0;
    IPCFIFOCNT = FIFO_ENABLE | FIFO_ERROR | FIFO_SEND_CLEAR;
    IPCFIFOSEND = 0x1234ABCD;
    IPCSYNC = A7_READY << 8;
    for (u32 r = 1;; r++)
    {
        while ((IPCSYNC & 0xF) == 1) ;                               /* the ARM9 asks for quiet: no main RAM (this code is in WRAM) */
        for (u32 i = 0; i < 64; i++) m[i] = r * 0x01000193u + i;
        for (u32 i = 0; i < 64; i++) if (m[i] != r * 0x01000193u + i) MB->val[1]++;
        MB->val[2] = r;
    }
}
