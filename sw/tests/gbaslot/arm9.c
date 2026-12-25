/* gbaslot.nds, ARM9: the DS's GBA slot (slot 2; docs/results/gba-slot-20261219) with the synthetic .gba of
   sim/ds/gba_slot/mkgba.py in it (core_top_ds "Insert Slot 2: GBA ROM File", data slot 13): its ROM header and
   pattern through 8-, 16- and 32-bit reads in three 4 KiB blocks, the 128 KiB flash chip's ID mode and a program, and
   the slot handed to the ARM7 (EXMEMCNT bit 7: the ARM9 then reads 0). With the slot empty every ROM read is all
   ones, so check 0 fails. */
#include "../common/con.h"
#include "../common/results.h"
#include "../common/ipc.h"

#define GROM8(a)  (*(volatile u8 *)(0x08000000u + (a)))
#define GROM16(a) (*(volatile u16 *)(0x08000000u + (a)))
#define GROM32(a) (*(volatile u32 *)(0x08000000u + (a)))
#define GSAV(a)   (*(volatile u8 *)(0x0A000000u + (a)))

static u32 pat(u32 o) { return o ^ 0xA5000000u; }   /* mkgba.py: the word at byte o >= 0x100 */

static void fcmd(u8 c)
{
    GSAV(0x5555) = 0xAA;
    GSAV(0x2AAA) = 0x55;
    GSAV(0x5555) = c;
}

int main(void)
{
    con_init();
    IPCFIFOCNT = FIFO_ENABLE | FIFO_ERROR | FIFO_SEND_CLEAR;
    res_begin("GBA SLOT", 8);
    EXMEMCNT = EXMEMCNT & ~0x80u;                   /* the slot to the ARM9 */

    res_check(0, "B2 96", GROM8(0xB2), 0x96);
    res_check(1, "TITLE", GROM32(0xA0), 0x53414247u);           /* "GBAS" */
    res_check(2, "W 0100", GROM32(0x100), pat(0x100));
    res_check(3, "W 7FFC", GROM32(0x7FFC), pat(0x7FFC));
    res_check(4, "H 1002", GROM16(0x1002), pat(0x1000) >> 16);

    fcmd(0x90);                                     /* the flash chip's ID (Sanyo 0x62 0x13) */
    u32 id = GSAV(0) | (u32)GSAV(1) << 8;
    fcmd(0xF0);
    res_check(5, "FLASH ID", id, 0x1362);

    fcmd(0xA0);                                     /* program one byte, read it back */
    GSAV(0x123) = 0x3C;
    res_check(6, "PROGRAM", GSAV(0x123), 0x3C);

    EXMEMCNT = EXMEMCNT | 0x80u;                    /* the slot to the ARM7: the ARM9 reads 0 */
    u32 v = GROM32(0xA0);
    EXMEMCNT = EXMEMCNT & ~0x80u;
    res_check(7, "ARM7 OWN", v, 0);

    res_finish();
    for (;;)
        ;
}
