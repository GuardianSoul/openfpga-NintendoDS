// gxwords v1 (docs/hw-reference.md "gxwords"): what DMA3 main RAM -> GXFIFO (0x04000400) costs per word, by the
// number of FIFO entries each word makes. R130 has two points: one entry a word (NOP headers, run 37 dmaslip) 2.08
// system cycles, four (packed MTX_IDENTITY x4, run 35 memtime) 5.00. The core's GX_EFLOOR spaces posted GX words
// by the entries of the word before, 4 / 5 / 8 / 10 clk_sys for 1-4 entries, with 2 and 3 interpolated: this probe
// pins those two before GX_NOGAP / GX_EFLOOR land on the release line.
//
// Words (MTX_IDENTITY = 0x15, no parameters; packed headers are read from the low byte up and stop at the first zero
// byte after the first command, GBATEK "GXFIFO"):
//   nop1   0x00000000  1 entry (the all-NOP header), run 37's control
//   id1    0x00000015  1 entry
//   id2    0x00001515  2 entries
//   id3    0x00151515  3 entries
//   id4    0x15151515  4 entries, run 35's control
//   alt14  0x00000015 / 0x15151515 alternating: 2.5 entries a word; additive costs give (id1 + id4) / 2
// Each case: DMA3 (32-bit, destination fixed, started at once) of 8, 24 and 40 words, best of 5 each, the engine idle
// and its FIFO empty before every run. Cost per word = (t(40) - t(8)) / 32, and (t(24) - t(8)) / 16 as the linearity
// check. At most 160 entries a run, so the 256-entry FIFO cannot fill even if the engine took none. The drain (DMA
// start to GXSTAT idle and empty) per word checks the entries: MTX_IDENTITY's engine time (GBATEK 19 cycles) times
// the entries a word, so id2 must drain at twice id1's rate if the DS makes two entries of 0x00001515.
// Hang-safe: every wait is bounded (DMA 1,000,000 polls, the engine 2,000,000), no CPU store into the FIFO, the
// source is whole 32-byte lines flushed (never invalidated). One CSV row per case as it is measured, each case a
// step of gxwords_v1_steps.txt (hw_step_begin / done), so a rerun after a hang goes on with the next case.
// Results: gxwords.csv, gxwords_info.txt, and the tb_ds result block at 0x023F0000 (core sims).
#include "../common/hwref.h"
#include "gxwords.h"
#include <stdio.h>

#define VERSION "gxwords 1"
#define STEPS "gxwords_v1_steps.txt"
#define REPS 5
#define NMAX 40

static u32 s_src[NMAX] __attribute__((aligned(32)));   // main RAM, 160 bytes = 5 whole lines

typedef struct { const char* name; u32 w0, w1; int entries_x2; } Case;   // w0 / w1 alternate (equal: one word)

static bool gx_idle(void)
{
	for (u32 i = 0; i < 2000000; i++) {
		u32 s = R_GXSTAT;
		if (!(s & GXSTAT_BUSY) && GXSTAT_LEVEL(s) == 0) return true;
	}
	g_gx_timeouts++;
	return false;
}

static s32 x100(u32 t1, u32 t2, u32 n1, u32 n2)
{
	s64 num = (s64)(s32)(t2 - t1) * 100, den = (s64)(n2 - n1);
	return (s32)((num >= 0 ? num + den / 2 : num - den / 2) / den);
}

// best of REPS at n words: false on a timeout (the engine never idle, or the DMA never ended)
static bool best(u32 n, u32* dma, u32* drain)
{
	*dma = *drain = ~0u;
	for (int r = 0; r < REPS; r++) {
		if (!gx_idle()) return false;
		u32 a, b;
		gw_run((u32)s_src, n, &a, &b);
		if (a == ~0u || b == ~0u) return false;
		if (a < *dma) *dma = a;
		if (b < *drain) *drain = b;
	}
	return true;
}

int main(void)
{
	hw_init(VERSION " - GX words by entries");
	static const Case cases[] = {
		{ "nop1",  0x00000000u, 0x00000000u, 2 },
		{ "id1",   0x00000015u, 0x00000015u, 2 },
		{ "id2",   0x00001515u, 0x00001515u, 4 },
		{ "id3",   0x00151515u, 0x00151515u, 6 },
		{ "id4",   0x15151515u, 0x15151515u, 8 },
		{ "alt14", 0x00000015u, 0x15151515u, 5 },
	};
	const int nc = sizeof cases / sizeof cases[0];
	static const u32 ns[3] = { 8, 24, 40 };
	// tb_ds test channel (tools/ds-tests/README.md "Result block"): DMA x100 cycles per word (8 -> 40) in case order
	struct { vu32 magic, n, mask, done, value[32]; } *res = (void*)0x023F0000;
	res->magic = 0x52545344; res->n = nc; res->done = 0; res->mask = (1u << nc) - 1;
	u16 powcnt = R_POWCNT1;
	R_POWCNT1 = powcnt | (1u << 2) | (1u << 3);   // 3D rendering and geometry on
	u32 st0 = R_GXSTAT;
	hw_csv_header("gxwords.csv", "case,word0,word1,entries_x2,t_dma8,t_dma24,t_dma40,t_drain8,t_drain24,t_drain40,"
	              "dma_x100_8_40,dma_x100_8_24,drain_x100_8_40,timeout\n");
	bool ok = gx_idle();
	int measured = 0;
	for (int i = 0; i < nc && ok; i++) {
		const Case* c = &cases[i];
		iprintf("\x1b[4;0H%d %-8s", i, c->name);
		if (!hw_step_begin(STEPS, c->name)) continue;   // done, or started before a hang
		for (int k = 0; k < NMAX; k++) s_src[k] = (k & 1) ? c->w1 : c->w0;
		DC_FlushRange(s_src, sizeof s_src);
		u32 td[3], tr[3];
		for (int j = 0; j < 3 && ok; j++) ok = best(ns[j], &td[j], &tr[j]);
		char line[200];
		int len;
		if (ok) {
			s32 c840 = x100(td[0], td[2], ns[0], ns[2]);
			res->value[i] = (u32)c840;
			len = snprintf(line, sizeof line, "%s,%08lx,%08lx,%d,%lu,%lu,%lu,%lu,%lu,%lu,%ld,%ld,%ld,0\n", c->name,
			               (unsigned long)c->w0, (unsigned long)c->w1, c->entries_x2, (unsigned long)td[0],
			               (unsigned long)td[1], (unsigned long)td[2], (unsigned long)tr[0], (unsigned long)tr[1],
			               (unsigned long)tr[2], (long)c840, (long)x100(td[0], td[1], ns[0], ns[1]),
			               (long)x100(tr[0], tr[2], ns[0], ns[2]));
			measured++;
		} else {
			len = snprintf(line, sizeof line, "%s,%08lx,%08lx,%d,,,,,,,,,,1\n", c->name, (unsigned long)c->w0,
			               (unsigned long)c->w1, c->entries_x2);
		}
		hw_append("gxwords.csv", line, len);
		hw_step_done(STEPS, c->name);
		iprintf("\x1b[%d;0H%-6s %s", 6 + i, c->name, ok ? "done" : "timeout");
	}
	gx_idle();
	R_POWCNT1 = powcnt;
	res->done = 1;
	Buf info = {0};
	buf_printf(&info, "%s\nbuilt %s %s\ncases measured this launch %d of %d; dma_timeouts %lu gx_timeouts %lu; GXSTAT at start"
	           " %08lx\ntimes are system cycles (33.514 MHz): DMA3 main RAM -> 0x04000400, 32-bit, destination fixed;"
	           " best of %d at 8, 24, 40 words; x100 = cycles per word x 100 (differential)\n", VERSION, __DATE__,
	           __TIME__, measured, nc, (unsigned long)g_dma_timeouts, (unsigned long)g_gx_timeouts,
	           (unsigned long)st0, REPS);
	buf_append(&info, "gxwords_info.txt");   // one block a launch (a rerun after a hang adds its own)
	iprintf("\x1b[14;0HDONE: %d of %d cases", measured, nc);
	hw_done();
}
