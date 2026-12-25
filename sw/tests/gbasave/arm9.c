/* gbasave.nds, ARM9: is a Pokemon GBA cartridge's 128 KiB save read right through the DS's GBA slot? For the real DS and
   the Pocket (Insert Slot 2: Cartridge). It reads what HeartGold's and Platinum's "Migrate from" reads, the same way
   (EXMEMCNT SRAM time 18 cycles, AA 55 B0 and the bank at 0, 4,096 byte loads a sector), and changes nothing: no erase
   or program command is ever sent. Top screen: the 32 sectors, "SS II CK N": physical sector, footer id, ok / BAD
   (checksum) / SIG (no Pokemon signature) / -- (erased), N = bytes that differed between the 4 passes (0-F, F = 15 or
   more). Bottom screen: the chip's ID, the verdicts and the first byte that differed. */
#include "../common/con.h"
#include "../common/ipc.h"

#define GSAV(a)   (*(volatile u8 *)(0x0A000000u + (a)))
#define GROM8(a)  (*(volatile u8 *)(0x08000000u + (a)))
#ifdef QUICK                                        /* (the simulation: DT_CF9 with -DQUICK) */
enum { PASSES = 1, SECT = 32, WAIT = 4 };
#else
enum { PASSES = 4, SECT = 32, WAIT = 60 };
#endif
static u8 ref[SECT * 4096] __attribute__((aligned(4)));
static u8 diff[SECT];

static void fcmd(u8 c) { GSAV(0x5555) = 0xAA; GSAV(0x2AAA) = 0x55; GSAV(0x5555) = c; }
static void bank(u32 b) { fcmd(0xB0); GSAV(0) = b; }
static void pause(u32 frames) { while (frames--) wait_vblank(); }

int main(void)
{
    con_init();
    IPCFIFOCNT = FIFO_ENABLE | FIFO_ERROR | FIFO_SEND_CLEAR;
    con_puts(TOP, 0, 0, PAL_YELLOW, "GBA SAVE  (SECTOR ID CHECK DIFF)");
    pause(WAIT);                                    /* (the Pocket looks for the cartridge every few frames) */
    EXMEMCNT = (EXMEMCNT & ~0x9Fu) | 3u;            /* the slot to the ARM9, SRAM 18 cycles, ROM 10/6 */

    char name[17];
    for (u32 i = 0; i < 16; i++) { u8 c = GROM8(0xA0 + i); name[i] = c >= 32 && c < 127 ? c : ' '; }
    name[16] = 0;
    con_printf(BOTTOM, 0, 0, PAL_WHITE, "CART %s", name);
    fcmd(0x90); pause(2);
    u32 m = GSAV(0), d = GSAV(1);
    fcmd(0xF0); GSAV(0x5555) = 0xF0; pause(2);
    con_printf(BOTTOM, 0, 1, (m == 0xC2 || m == 0x62) ? PAL_GREEN : PAL_RED, "FLASH ID %x %x", m, d);

    u32 nd = 0, fa = 0, fv = 0, fr = 0, fp = 0;
    for (u32 p = 0; p < PASSES; p++) {
        con_printf(BOTTOM, 0, 2, PAL_WHITE, "PASS %u OF %u", p + 1, (u32)PASSES);
        for (u32 s = 0; s < SECT; s++) {
            bank(s >> 4);
            volatile u8 *g = &GSAV((s & 15) << 12);
            u8 *r = ref + (s << 12);
            for (u32 i = 0; i < 4096; i++) {
                u8 v = g[i];
                if (p == 0) r[i] = v;
                else if (v != r[i]) {
                    if (!nd++) { fa = s << 12 | i; fv = v; fr = r[i]; fp = p; }
                    if (diff[s] < 15) diff[s]++;
                }
            }
        }
    }
    bank(0);

    u32 good = 0, bad = 0, blank = 0, cnt[2] = { 0, 0 }, ids[2] = { 0, 0 };
    for (u32 s = 0; s < SECT; s++) {
        const u32 *w = (const u32 *)(ref + (s << 12));
        u32 id = ((const u16 *)w)[0xFF4 / 2], ck = ((const u16 *)w)[0xFF6 / 2], sum = 0, ff = 1;
        for (u32 i = 0; i < 0xF80 / 4; i++) sum += w[i];
        for (u32 i = 0; i < 1024; i++) ff &= w[i] == 0xFFFFFFFFu;
        sum = (sum + (sum >> 16)) & 0xFFFF;
        const char *t = "ok ";
        u32 c = PAL_GREEN;
        if (ff) { t = "-- "; c = PAL_YELLOW; if (s < 28) blank++; }
        else if (w[0xFF8 / 4] != 0x08012025u) { t = "SIG"; c = s < 28 ? PAL_RED : PAL_WHITE; if (s < 28) bad++; }
        else if (s < 28 && sum != ck) { t = "BAD"; c = PAL_RED; bad++; }
        else if (s < 28) { good++; cnt[s / 14] = w[0xFFC / 4]; if (id < 14) ids[s / 14] |= 1u << id; }
        con_printf(TOP, (s >> 4) * 16, 2 + (s & 15), diff[s] ? PAL_RED : (int)c, "%u %x %s %x", s, id & 0xFF, t, (u32)diff[s]);
    }
    con_printf(BOTTOM, 0, 2, PAL_WHITE, "%u PASSES DONE", (u32)PASSES);
    con_printf(BOTTOM, 0, 4, nd ? PAL_RED : PAL_GREEN, "READS THAT DIFFER %u", nd);
    if (nd) con_printf(BOTTOM, 0, 5, PAL_RED, "FIRST %x PASS %u: %x THEN %x", fa, fp + 1, fr, fv);
    con_printf(BOTTOM, 0, 7, bad ? PAL_RED : PAL_GREEN, "SECTORS OK %u BAD %u BLANK %u", good, bad, blank);
    for (u32 k = 0; k < 2; k++)
        con_printf(BOTTOM, 0, 8 + k, ids[k] == 0x3FFF ? PAL_GREEN : PAL_RED, "SLOT %u %s COUNT %u", k + 1, ids[k] == 0x3FFF ? "COMPLETE" : "NOT WHOLE", cnt[k]);
    u32 same = 1;
    for (u32 i = 0; i < 0x10000; i += 4) same &= *(u32 *)(ref + i) == *(u32 *)(ref + 0x10000 + i);
    con_printf(BOTTOM, 0, 10, same ? PAL_RED : PAL_GREEN, same ? "BANK SWITCH: BOTH BANKS EQUAL" : "BANK SWITCH WORKS");
    con_printf(BOTTOM, 0, 12, PAL_WHITE, "CRC %x %x", swi_crc16(0xFFFF, ref, 0x10000), swi_crc16(0xFFFF, ref + 0x10000, 0x10000));
    con_puts(BOTTOM, 0, 14, PAL_YELLOW, "DONE. PLEASE TAKE A PHOTO");
    con_puts(BOTTOM, 0, 15, PAL_YELLOW, "OF BOTH SCREENS");
    R32(0x023F0000) = 0x53415645; R32(0x023F0004) = good; R32(0x023F0008) = bad; R32(0x023F000C) = m | d << 8;   /* the simulation reads these */
    for (;;) ;
}
