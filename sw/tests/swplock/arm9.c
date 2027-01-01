/* swplock.nds: SWP holds the bus from its read to its write, so a lock never has two owners (lock.h).
   Bottom screen: turns, and how often the other CPU was inside at the same time. OK: 0. */
#include "../common/con.h"
#include "../common/ipc.h"
#include "lock.h"
int main(void)
{
    con_init();
    IPCFIFOCNT = FIFO_ENABLE | FIFO_ERROR | FIFO_SEND_CLEAR;
    POWCNT1 = 0x820F;
    for (int i = 0; i < 8; i++) (&LOCK)[i] = 0;
    con_printf(1, 1, 2, 0, "SWP LOCK, BOTH CPUS");
    GO = 1;
    u32 s = 7, last = 0;
    for (;;) {
        turn(0, s >> 7); s = s * 5 + 1;
        u32 v = R16(0x04000006);
        if (v == 192 && last != 192) {
            while (swp(1)) {}
            u32 lost = MINE(0) + MINE(1) - COUNT, bad = BAD(0) + BAD(1);
            u32 a = MINE(0), b = MINE(1);
            LOCK = 0;
            con_printf(1, 1, 5, 0, "TURNS ARM9 %u ARM7 %u   ", a, b);
            con_printf(1, 1, 7, bad | lost ? 2 : 1, "TWO OWNERS %u  LOST %u  %s ", bad, lost, bad | lost ? "FAIL" : "OK");
        }
        last = v;
    }
}
