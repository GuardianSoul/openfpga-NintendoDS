// mathprobe v1: the DS's square-root and divider results for a few edge cases
// (docs/core-vs-ds.md R393). Adapted from Jello's sw/tests/mathprobe (public
// PR 7). Records what the DS returns; no verdict is baked in: `floor` is the
// exact root for reference, melonDS truncates its trial term and returns
// 0x80000001 / 0xFFFFFFFF for BUG62P1 / TOPSQM1.
// Results: mathprobe_v1.csv, mathprobe_v1_info.txt in /hwref.
#include "../common/hwref.h"
#include <stdio.h>
#include <string.h>

#define VERSION "mathprobe 1"
#define PROGRESS "mathprobe_v1_progress.txt"
#define POLL_LIMIT 1000000u

#define R_DIVCNT   REG16(0x04000280)
#define R_NUMER_L  REG32(0x04000290)
#define R_NUMER_H  REG32(0x04000294)
#define R_DENOM_L  REG32(0x04000298)
#define R_DENOM_H  REG32(0x0400029C)
#define R_DIVRES_L REG32(0x040002A0)
#define R_DIVRES_H REG32(0x040002A4)
#define R_REM_L    REG32(0x040002A8)
#define R_REM_H    REG32(0x040002AC)
#define R_SQRTCNT  REG16(0x040002B0)
#define R_SQRTRES  REG32(0x040002B4)
#define R_SQRT_L   REG32(0x040002B8)
#define R_SQRT_H   REG32(0x040002BC)

static const struct { u32 lo, hi, mode, floor; const char* name; } roots[] = {
	{0x00000000u, 0x00000000u, 1, 0x00000000u, "ZERO64"},
	{0x00000051u, 0x00000000u, 1, 0x00000009u, "NINE64"},
	{0xFFFFFFFFu, 0x3FFFFFFFu, 1, 0x7FFFFFFFu, "BELOW62"},
	{0x00000000u, 0x40000000u, 1, 0x80000000u, "AT62"},
	{0x00000001u, 0x40000000u, 1, 0x80000000u, "BUG62P1"},
	{0x00000000u, 0xFFFFFFFEu, 1, 0xFFFFFFFEu, "TOPSQM1"},
	{0x00000001u, 0xFFFFFFFEu, 1, 0xFFFFFFFFu, "TOPSQ"},
	{0xFFFFFFFFu, 0xFFFFFFFFu, 1, 0xFFFFFFFFu, "MAX64"},
	{0xFFFFFFFFu, 0xA5A5A5A5u, 0, 0x0000FFFFu, "HIIGN32"},   // 32-bit mode: the high word is ignored
};
#define ROOTS (int)(sizeof roots / sizeof roots[0])

// Bounded: a busy bit that never clears is recorded, not waited on forever.
static bool wait_ready(vu16* cnt)
{
	for (u32 i = 0; i < POLL_LIMIT; i++)
		if (!(*cnt & 0x8000u)) return true;
	return false;
}

int main(void)
{
	hw_init(VERSION " - square root and divider edge cases");
	if (!hw_fat_ok) { hw_status("SD unavailable"); hw_done(); }
	if (!hw_step_begin(PROGRESS, "run")) {
		hw_status("Already run (or cut off):\nsee " PROGRESS);
		hw_done();
	}
	Buf b = {0};
	buf_printf(&b, "case,name,mode,param_hi,param_lo,result,ready,floor\n");
	int same = 0;
	for (int i = 0; i < ROOTS; i++) {
		int irq = enterCriticalSection();   // no other math user between the writes and the read
		R_SQRT_L = roots[i].lo;
		R_SQRT_H = roots[i].hi;
		R_SQRTCNT = (u16)roots[i].mode;
		bool ready = wait_ready(&R_SQRTCNT);
		u32 res = R_SQRTRES;
		leaveCriticalSection(irq);
		same += ready && res == roots[i].floor;
		buf_printf(&b, "%d,%s,%lu,%08lx,%08lx,%08lx,%d,%08lx\n", i, roots[i].name, (unsigned long)roots[i].mode,
		           (unsigned long)roots[i].hi, (unsigned long)roots[i].lo, (unsigned long)res, ready,
		           (unsigned long)roots[i].floor);
		hw_status("%-8s %08lx%s", roots[i].name, (unsigned long)res, ready ? "" : " (busy)");
	}
	// Divider, raw only: INT_MIN / -3 (64-bit numerator, mode 0), then only the
	// denominator's low word changes to -1 (INT_MIN / -1, the overflow case).
	u32 d[2][5]; bool dr[2];
	int irq = enterCriticalSection();
	R_NUMER_L = 0x80000000u; R_NUMER_H = 0xFFFFFFFFu;
	R_DENOM_L = 0xFFFFFFFDu; R_DENOM_H = 0xFFFFFFFFu;
	R_DIVCNT = 0;
	dr[0] = wait_ready(&R_DIVCNT);
	d[0][0] = R_DIVRES_L; d[0][1] = R_DIVRES_H; d[0][2] = R_REM_L; d[0][3] = R_REM_H; d[0][4] = R_DIVCNT;
	R_DENOM_L = 0xFFFFFFFFu;
	dr[1] = wait_ready(&R_DIVCNT);
	d[1][0] = R_DIVRES_L; d[1][1] = R_DIVRES_H; d[1][2] = R_REM_L; d[1][3] = R_REM_H; d[1][4] = R_DIVCNT;
	leaveCriticalSection(irq);
	static const char* dn[2] = {"DIV_SEED", "DIV_OVER"};
	buf_printf(&b, "\ncase,name,ready,quot_hi,quot_lo,rem_hi,rem_lo,divcnt\n");
	for (int k = 0; k < 2; k++)
		buf_printf(&b, "%d,%s,%d,%08lx,%08lx,%08lx,%08lx,%04lx\n", ROOTS + k, dn[k], dr[k], (unsigned long)d[k][1],
		           (unsigned long)d[k][0], (unsigned long)d[k][3], (unsigned long)d[k][2], (unsigned long)d[k][4]);
	bool ok = buf_write(&b, "mathprobe_v1.csv");
	char info[160];
	int n = snprintf(info, sizeof info, "%s\nroots equal to the exact floor: %d of %d\n", VERSION, same, ROOTS);
	ok = hw_write("mathprobe_v1_info.txt", info, n) && ok;
	ok = ok && hw_step_done(PROGRESS, "run");
	hw_status("roots exact: %d/%d\n%s", same, ROOTS, ok ? "saved, done" : "SD WRITE FAILED");
	hw_done();
}
