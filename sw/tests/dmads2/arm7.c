/* dmads2.nds, ARM7: halts for good. Its code is in WRAM, which is the DS's own memory but in the core shares the bus with the DMA: a loop here
   put 8 to 9 cycles into every few units of the ARM9's DMAs (first run, 2026-12-31). */
#include "../common/ds.h"
#include "../common/ipc.h"

int main(void)
{
    R32(0x04000210) = 0;                                         /* IE: nothing wakes it */
    IPCSYNC = A7_READY << 8;
    for (;;) __asm__ volatile("swi 0x060000" ::: "r0", "r1", "r2", "r3", "r12", "lr", "memory");
}
