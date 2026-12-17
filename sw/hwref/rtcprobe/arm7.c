// rtcprobe v1, ARM7 side: runs Jello's RTC observation (sw/tests/rtcprobe/probe.c,
// public PR 7) on the raw RTC port with IRQs off, in clock-test mode. The probe
// never resets the RTC or writes status 2 or the alarms, skips the clock tests
// on any nonzero status 2 or an invalid date, and writes the saved time back
// (advanced by the elapsed seconds) itself. Calico's RTC driver is not started,
// so nothing else touches the port.
#include <calico.h>
#include "protocol.h"
#define RTC_PROBE_HOST          // the probe's own u8/u32 typedefs, not sw/tests' ds.h
#include "../../tests/rtcprobe/probe.c"

#define R16(a) (*(volatile u16*)(a))
#define R32(a) (*(volatile u32*)(a))

static rtc_log out __attribute__((section(".main.d"), aligned(32)));

static void pause_io(void) { for (volatile int i = 0; i < 32; i++) __asm__ volatile("nop"); }
u32 rtc_port_read(u32 offset, u32 width)
{
	u32 a = 0x04000138 + offset;
	u32 v = width == 1 ? *(volatile u8*)a : width == 2 ? R16(a) : R32(a);
	pause_io(); return v;
}
void rtc_port_write(u32 offset, u32 width, u32 v)
{
	u32 a = 0x04000138 + offset;
	if (width == 1) *(volatile u8*)a = v; else if (width == 2) R16(a) = v; else R32(a) = v;
	pause_io();
}
// TM0 at F/1024 cascaded into TM1: RTC_TIMER_HZ ticks a second.
u32 rtc_now(void)
{
	u32 hi, lo, again;
	do { hi = R16(0x04000104); lo = R16(0x04000100); again = R16(0x04000104); } while (hi != again);
	return (hi << 16) | lo;
}

static void run(void)
{
	R16(0x04000102) = 0; R16(0x04000106) = 0; R16(0x04000100) = 0; R16(0x04000104) = 0;
	R16(0x04000106) = 0x84; R16(0x04000102) = 0x83;
	ArmIrqState irq = armIrqLockByPsr();
	rtc_probe(&out, 1);
	armIrqUnlockByPsr(irq);
	R16(0x04000102) = 0; R16(0x04000106) = 0;
	pxiSend(RP_CH, RP_DONE);
}

int main(void)
{
	envReadNvramSettings(); keypadStartExtServer();
	lcdSetIrqMask(DISPSTAT_IE_ALL, DISPSTAT_IE_VBLANK); irqEnable(IRQ_VBLANK);
	pmInit(); blkInit();
	static u32 slots[4]; static Mailbox mb; mailboxPrepare(&mb, slots, 4); pxiSetMailbox(RP_CH, &mb);
	while (pmMainLoop()) {
		u32 msg;
		while (mailboxTryRecv(&mb, &msg)) {
			if (msg == RP_PING) pxiSend(RP_CH, (u32)&out - 0x02000000u);
			else if (msg == RP_RUN) run();
		}
		threadIrqWait(true, IRQ_VBLANK);
	}
	return 0;
}
