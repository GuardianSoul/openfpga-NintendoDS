/* a7wsnd.nds, ARM9: see arm7.c. Ten checks, the case shown before it starts: a picture that stays at one is a hang. The value is the
   ARM7's time for 256 accesses (33.5 MHz), 0 when no answer came. */
#include "../common/con.h"
#include "../common/ds.h"
#include "../common/ipc.h"
#include "../common/results.h"

int main(void)
{
    static const char *const nm[5] = { "NO SOUND", "SAME LINE", "NEXT LINE", "SHARED WRAM", "MAIN RAM" };
    con_init();
    res_begin("A7WSND", 10);
    int up = a7_wait_ready();
    for (u32 c = 0; c < 10; c++)
    {
        con_printf(BOTTOM, 0, 20, PAL_YELLOW, "RUNNING %u", c);
        u32 w = c & 1 ? 0x1300u ^ 0x100u : 0x12341234u;               /* the last of an even number of stores */
        int ok = up && a7_cmd(c + 1);
        res_record(c, nm[c >> 1], ok ? MB->val[2] : 0, ok && MB->val[3] == w);
        if (!ok) up = 0;
    }
    res_finish();
    for (;;) wait_vblank();
}
