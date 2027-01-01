/* dmarules.nds, ARM7: on the ARM9's word through IPCSYNC, DMA0 at VBlank, 16 stamps of timer 0 into main RAM. No access to main RAM
   of its own (this code is in WRAM), so only the DMAs meet there. */
#include "../common/ds.h"
#include "../common/ipc.h"

int main(void)
{
    TM_CNT_L(0) = 0; TM_CNT_H(0) = TM_ENABLE;
    IPCSYNC = A7_READY << 8;
    for (u32 last = 0;;)
    {
        u32 c = IPCSYNC & 0xF;
        if (c == last) continue;
        last = c;
        if (c & 1) { DMA_SAD(0) = 0x04000100; DMA_DAD(0) = 0x02310000; DMA_CNT(0) = 0; DMA_CNT(0) = DMA_ENABLE | DMA_32BIT | DMA_SRC_FIX | 1u << 28 | 16; }
        IPCSYNC = c << 8;
    }
}
