/* swplock.nds, ARM7: takes the lock again and again while the ARM9 does (lock.h) */
#include "../common/ds.h"
#include "../common/ipc.h"
#include "lock.h"
int main(void)
{
    MB->cmd = 0; MB->ack = 0;
    IPCSYNC = A7_READY << 8;
    for (u32 s = 1;; s = s * 5 + 3) if (GO) { turn(1, s >> 7); for (volatile u32 i = s >> 9 & 7; i; i--) {} }
}
