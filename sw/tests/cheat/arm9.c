/* cheat.nds (docs/results/cheats-20261222), ARM9: run with list.txt's codes; without cheats every check but 0 and 1 fails */
#include "../common/con.h"
#include "../common/results.h"
#include "../common/ipc.h"
#define C 0x02300000u

static void frame_done(void)            /* past this frame's codes */
{
    while (VCOUNT != 191) ;
    while (VCOUNT != 230) ;
}

int main(void)
{
    for (u32 i = 0; i < 0x100; i += 4) R32(C + i) = 0;      /* (main RAM starts with anything) */
    con_init();
    res_begin("CHEATS", 16);
    a7_wait_ready();
#ifdef RESTART
    /* the first run: the cheats count frames and the ARM7 is whole, then it switches the DS off (core_top_ds PWR_RESTART starts it
       again); the second run makes all the checks */
    if (MB->val[5] < 4)
    {
        for (int i = 0; i < 3; i++) frame_done();
        u32 n = R32(C + 0x10);
        for (int i = 0; i < 4; i++) frame_done();
        n = R32(C + 0x10) - n;
        a7_cmd(n == 4 ? 2 : 3);
        con_printf(BOTTOM, 0, 22, PAL_WHITE, "FIRST RUN %d", n);
        for (;;) ;
    }
#endif
    for (int i = 0; i < 6; i++) frame_done();
    u32 a = R32(C + 0x10), b = R32(C + 0x14);
    for (int i = 0; i < 8; i++) frame_done();
    u32 frames = R32(C + 0x10) - a, fourth = R32(C + 0x14) - b;
    a7_cmd(1);
    /* the ARM7: no register, flag or stack word changed, and it did pass its loops */
    res_check(0, "A7 WRONG", MB->val[0], 0);
    res_record(1, "A7 LOOPS", MB->val[1], MB->val[1] > 20);
    res_check(2, "WORD", R32(C), 0x12345678);
    res_check(3, "HALFBYTE", R32(C + 4), 0xEE00ABCD);
    res_check(4, "ARM7WRAM", MB->val[2], 0xC0DE0007);
    res_check(5, "FRAMES", frames, 8);
    res_check(6, "FOURTH", fourth, 2);
    res_check(7, "NOKEY", R32(C + 0x20), 1);
    res_check(8, "KEY", R32(C + 0x24), 0);
    res_check(9, "LOOP0", R32(C + 0x40), 5);
    res_check(10, "LOOP7", R32(C + 0x5C), 12);
    res_check(11, "LOOPEND", R32(C + 0x60), 0);
    res_check(12, "DATA", R32(C + 0x88), 0x000A0908);
    res_check(13, "COPY", R32(C + 0xA4) ^ R32(C + 0xA8), 0x07060504 ^ 0x000A0908);
    /* the program's window: the game's writes go nowhere */
    res_check(14, "WINDOW", MB->val[3], MB->val[4]);
    frame_done(); frame_done();
    res_record(15, "STILL ON", R32(C + 0x10) - a, R32(C + 0x10) - a >= 10);
    res_finish();
    for (;;) ;
}
