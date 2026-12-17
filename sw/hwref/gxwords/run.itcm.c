// gxwords: the timed DMA, in ITCM (no bus fetches while DMA3 holds the bus). One run: DMA3 main RAM -> GXFIFO,
// n words, 32-bit, destination fixed, started at once; returns the DMA's time (start to its enable bit clear) and
// the drain's (start to GXSTAT not busy with the FIFO empty), both in system cycles (TM0+TM1). Every wait is bounded:
// a DMA still running after the bound is stopped (a timeout), a drain past its bound is returned as ~0.
#include "../common/hwref.h"
#include "gxwords.h"

#define R_DMA3SAD REG32(0x040000D4)
#define R_DMA3DAD REG32(0x040000D8)
#define R_DMA3CNT REG32(0x040000DC)

u32 g_dma_timeouts ITCM_DATA;
u32 g_gx_timeouts ITCM_DATA;

void gw_run(u32 src, u32 n, u32* t_dma, u32* t_drain)
{
	ArmIrqState st = armIrqLockByPsr();
	R_DMA3CNT = 0;
	R_DMA3SAD = src;
	R_DMA3DAD = 0x04000400;
	u32 i = 0, j = 0;
	u32 t0 = now32();
	R_DMA3CNT = (1u << 31) | (1u << 26) | (2u << 21) | n;   // enable, 32-bit, start now, destination fixed
	while ((R_DMA3CNT & (1u << 31)) && ++i < 1000000) {}
	u32 t1 = now32();
	for (;;) {
		u32 s = R_GXSTAT;
		if (!(s & GXSTAT_BUSY) && GXSTAT_LEVEL(s) == 0) break;
		if (++j >= 2000000) break;
	}
	u32 t2 = now32();
	if (i >= 1000000) { R_DMA3CNT = 0; g_dma_timeouts++; t1 = ~0u; }
	if (j >= 2000000) { g_gx_timeouts++; t2 = ~0u; }
	armIrqUnlockByPsr(st);
	*t_dma = t1 == ~0u ? ~0u : t1 - t0;
	*t_drain = t2 == ~0u ? ~0u : t2 - t0;
}
