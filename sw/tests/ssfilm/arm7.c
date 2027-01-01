/* ssfilm.nds, ARM7: nothing (FIQ on, so that the save program can come in). */
#include "../common/ds.h"
#include "../common/ipc.h"

int main(void)
{
    MB->cmd = 0; MB->ack = 0;
    __asm__ volatile("msr cpsr_c, #0x9F");
    IPCSYNC = A7_READY << 8;
    for (;;) ;
}
