/* sssnd.nds, ARM9: a save state's sound channels (sw/tests/sssnd/arm7.c, sim/pocket_ds/sssnd.sh); it waits for interrupts, as a game does. */
#include "../common/ds.h"
#include "../common/ipc.h"

int main(void)
{
    __asm__ volatile("msr cpsr_c, #0x9F");                           /* FIQ on: the save program's way in */
    R16(0x04000204) |= 0x880;
    IPCSYNC = 0;
    R16(0x04000004) = 8; R32(0x04000210) = 1; R32(0x04000208) = 0;
    for (;;)
    {
        __asm__ volatile("mcr p15, 0, %0, c7, c0, 4" :: "r"(0));
        R32(0x04000214) = 1;
    }
}
