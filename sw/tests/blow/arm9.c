/* blow.nds, ARM9: the verdict on what the ARM7 heard (arm7.c), and that neither the pen nor the game's keys saw the button. */
#include "../common/con.h"
#include "../common/results.h"
#include "../common/ipc.h"

int main(void)
{
    u32 keys = 0;
    for (int i = 0; i < 12; i++)
        MB->val[i] = ~0u;
    int a7 = a7_wait_ready();
    MB->cmd = 1;
    for (int n = 0; MB->ack != 1 && n < 3000000; n++)
        keys |= ~R16(0x04000130) & 0x3FF;
    a7 &= MB->ack == 1;
    volatile u32 *v = MB->val;
    con_init();
    res_begin("BLOW", 14);
    res_check(0, "A7", a7, 1);
    for (int k = 0; k < 2; k++) {                   /* 12 bits, 8 bits: held for 3 frames, 402 samples at 8 kHz, about 49 changes of side */
        volatile u32 *r = v + 6 * k;
        res_record(1 + 6 * k, "QUIET", r[0], r[0] > 50 && r[0] != ~0u);
        res_record(2 + 6 * k, "NOISE", r[1], r[1] >= 380 && r[1] <= 425);
        res_check(3 + 6 * k, "AWAY", r[2], 0);
        res_check(4 + 6 * k, "SAME", r[3], 0);
        res_record(5 + 6 * k, "SIDES", r[4], r[4] >= 20 && r[4] <= 90);
        res_check(6 + 6 * k, "AFTER", r[5], 64);
    }
    res_check(13, "KEYS", keys, 0);
    res_finish();
    for (;;)
        ;
}
