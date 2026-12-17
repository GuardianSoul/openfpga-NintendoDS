// rtcprobe v1: how the DS's RTC (Seiko S-35180) treats the 0x138/0x139 port at
// different widths, invalid BCD date/time writes and 12-hour mode
// (docs/core-vs-ds.md M2, R121). The ARM7 (rtcprobe/arm7.c) runs Jello's probe
// (sw/tests/rtcprobe, public PR 7) and restores the clock itself; this side
// only starts it, waits (bounded) and saves the raw log.
// Results in /hwref: rtcprobe_v1.bin (the rtc_log, sw/tests/rtcprobe/probe.h),
// rtcprobe_v1.csv (its rows), rtcprobe_v1_info.txt.
#include "../common/hwref.h"
#define RTC_PROBE_HOST
#include "../../tests/rtcprobe/probe.h"
#include "protocol.h"
#include <stdio.h>
#include <string.h>

#define VERSION "rtcprobe 1"
#define PROGRESS "rtcprobe_v1_progress.txt"
#define SYS_HZ 33513982u

static Mailbox mb; static u32 slots[4];

static bool recv(u32* msg, u32 seconds)
{
	u32 t = now32();
	while (!mailboxTryRecv(&mb, msg))
		if (now32() - t > seconds * SYS_HZ) return false;
	return true;
}

static void hex7(Buf* b, const char* name, const u8* d)
{
	buf_printf(b, "%s", name);
	for (int i = 0; i < 7; i++) buf_printf(b, " %02x", d[i]);
	buf_printf(b, "\n");
}

int main(void)
{
	hw_init(VERSION " - RTC port, invalid dates, 12-hour mode");
	if (!hw_fat_ok) { hw_status("SD unavailable"); hw_done(); }
	// A run cut off (power loss mid-test) is not repeated: the clock may need
	// setting in the DS menu, and the journal says it never finished.
	if (!hw_step_begin(PROGRESS, "run")) {
		hw_status("Already run (or cut off):\nsee " PROGRESS "\nCheck the DS clock.");
		hw_done();
	}
	mailboxPrepare(&mb, slots, 4); pxiSetMailbox(RP_CH, &mb);
	u32 off;
	pxiSend(RP_CH, RP_PING);
	if (!recv(&off, 5) || off >= 0x01000000u) { hw_status("ARM7 did not answer"); hw_done(); }
	hw_status("Running, about 3 s.\nKeep the power on.");
	u32 msg;
	pxiSend(RP_CH, RP_RUN);
	// The ARM7 needs up to 2 s for a second edge plus the elapsed seconds.
	if (!recv(&msg, 15) || msg != RP_DONE) { hw_status("ARM7 timed out: check the DS clock"); hw_done(); }
	// calico's ARM7 data sits in main RAM's top mirror (0x02FCxxxx), outside the ARM9's
	// map: read it through the 4 MiB base mapping (the same RAM).
	const rtc_log* l = (const rtc_log*)(0x02000000u + (off & 0x3FFFFFu));
	DC_InvalidateRange(l, sizeof *l);
	rtc_log log = *l;
	bool ok = hw_write("rtcprobe_v1.bin", &log, sizeof log);
	Buf b = {0};
	buf_printf(&b, "kind,a,b,c,d\n");
	for (u32 i = 0; i < log.count && i < 16; i++)
		buf_printf(&b, "%02lx,%08lx,%08lx,%08lx,%08lx\n", (unsigned long)log.rows[i].kind, (unsigned long)log.rows[i].a,
		           (unsigned long)log.rows[i].b, (unsigned long)log.rows[i].c, (unsigned long)log.rows[i].d);
	ok = buf_write(&b, "rtcprobe_v1.csv") && ok;
	Buf t = {0};
	buf_printf(&t, "%s\nmagic %08lx done %lu mode %lu outcome %lu rows %lu\n"
	               "(outcome 1 done, 2 CS high, 3 status2 nonzero: clock tests skipped, 4 invalid date, 5 no second edge, 6 restore differs)\n"
	               "io %04lx status1 %02lx->%02lx status2 %02lx->%02lx\n"
	               "elapsed %lu ticks, +%lu s, edge bracket %lu, restore %lu ticks\n",
	           VERSION, (unsigned long)log.magic, (unsigned long)log.done, (unsigned long)log.mode,
	           (unsigned long)log.outcome, (unsigned long)log.count, (unsigned long)log.saved_io,
	           (unsigned long)log.saved_s1, (unsigned long)log.final_s1, (unsigned long)log.saved_s2,
	           (unsigned long)log.final_s2, (unsigned long)log.elapsed_ticks, (unsigned long)log.added_seconds,
	           (unsigned long)log.edge_bracket_ticks, (unsigned long)log.restore_ticks);
	hex7(&t, "old", log.saved); hex7(&t, "set", log.expected); hex7(&t, "got", log.restored);
	ok = buf_write(&t, "rtcprobe_v1_info.txt") && ok;
	ok = ok && log.magic == RTC_LOG_MAGIC && log.done && hw_step_done(PROGRESS, "run");
	hw_status("outcome %lu, %lu rows\n%s", (unsigned long)log.outcome, (unsigned long)log.count,
	          ok ? "saved, done" : "SD WRITE OR LOG FAILED");
	if (log.outcome == RTC_RESTORE_MISMATCH) hw_status("Clock restore differs:\ncheck the DS clock.");
	hw_done();
}
