/* ssfilm.nds: a save state made and loaded while the game reads its card without a gap, as a film does (Kirby Super Star Ultra's intro).
   QUIET frames without the card, then BLOCKS blocks of 512 bytes one behind the other, checked against the ROM's pattern (mknds.py):
   three by the card's DMA, the fourth by the CPU. The bench asks for a save in the quiet part and a load in the film, or both in the film
   (+ss_rom): after a load the part it was saved in must go on, and every block must be right. */
#include "../common/con.h"
#include "../common/results.h"
#include "../common/ipc.h"
#include "../cart/card.h"

#define QUIET 8u
#define BLOCKS 1200u
#define PAT 0x20000u
static u32 buf[128];

static void read_dma(u32 addr)
{
    card_cmd(0xB7, addr);
    DMA_SAD(0) = 0x04100010; DMA_DAD(0) = (u32)buf;
    DMA_CNT(0) = DMA_ENABLE | DMA_32BIT | DMA_REPEAT | DMA_SRC_FIX | DMA9_START_CARD | 1;
    ROMCTRL = ROMCTRL_START | ROMCTRL_RESB | ROMCTRL_BLK(1) | ROMCTRL_NORMAL;
    while (ROMCTRL & ROMCTRL_START) ;
    DMA_CNT(0) = 0;
}

int main(void)
{
    con_init();
    res_begin("SSFILM", 3);
    RESULT->magic = 0;
    int up = a7_wait_ready();
    EXMEMCNT &= ~0x0800;                                         /* the card to the ARM9: an import of melonDS's direct boot has it with the ARM7 */
    __asm__ volatile("msr cpsr_c, #0x9F");                       /* FIQ on: the save program's way in */
    RESULT->magic = RESULT_MAGIC;                                /* the bench counts from here */
    for (u32 i = 0; i < QUIET; i++) { while (VCOUNT != 200) ; while (VCOUNT == 200) ; }
    u32 bad = 0, first = 0;
    for (u32 n = 0; n < BLOCKS; n++)
    {
        u32 a = PAT + 512 * n, w = 0;
        for (u32 i = 0; i < 128; i++) buf[i] = 0;
        if ((n & 3) == 3) card_read_poll(a, buf); else read_dma(a);
        for (u32 i = 0; i < 128; i++) w += buf[i] != (((a + 4 * i) * 0x9E3779B1u) ^ 0xC3A5F00Fu);
        if (w && !bad++) first = n + 1;
    }
    res_check(0, "A7 UP", up, 1);
    res_check(1, "BAD BLOCKS", bad, 0);
    res_check(2, "FIRST BAD", first, 0);
    res_finish();
    for (;;) ;
}
