#pragma once
#include <nds.h>
#define ITCM_DATA __attribute__((section(".itcm")))
void gw_run(u32 src, u32 n, u32* t_dma, u32* t_drain);
extern u32 g_dma_timeouts, g_gx_timeouts;
