/* wifiram.nds, ARM9: shows what the ARM7 found (arm7.c). */
#include "../common/ds.h"
#include "../common/con.h"
#include "../common/results.h"
#include "../common/ipc.h"

int main(void)
{
    static const char *const nm[8] = {"TX32", "TX123", "BESIDE", "RX", "TXALL", "RXWRAP", "DIRECT", "BB"};
    static const u32 want[8] = {0, 0, 0, 0, 0, 0, 0x1234FEDC, 0x5A};
    res_begin("WIFI RAM PORTS", 8);
    MB->ack = 0;
    IPCSYNC = 9 << 8;
    WAIT_UNTIL(MB->ack == 0x7D, 240);
    for (int i = 0; i < 8; i++)
        res_check(i, nm[i], MB->val[i], want[i]);
    res_finish();
    for (;;)
        ;
}
