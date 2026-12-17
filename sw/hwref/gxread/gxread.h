// gxread: timed reads of the geometry result registers (read.itcm.c) and their data.
#pragma once
#include "../gxtime/gxtime.h"

enum { RK_NONE, RK_LDR, RK_LDM16, RK_POLL0, RK_LDRH };   // the timed access
enum { H_NOW, H_QUEUE, H_PENDING };                  // how the writes reach the engine

typedef struct {
	u32 fine;        // TM0 ticks (system cycles) around the access, the 16-bit delta resolved by `coarse`
	u32 coarse;      // now32() before and after (includes now32's own reads)
	u32 v[16];       // value(s) read; RK_POLL0: v[0] GXSTAT seen first, v[1] GXSTAT at the end, v[2] loop count
	u32 st_after;    // GXSTAT right after the access
	u32 idle;        // ticks from just before the access until GXSTAT busy clears (bounded)
	u32 st_end;      // GXSTAT then
	u32 vc_writes;   // VCOUNT when the last write was done (H_QUEUE: must be < 192)
	u32 level0;      // H_QUEUE: FIFO level after the writes (the engine held by the SWAP)
	u32 release;     // H_QUEUE: ticks from VCOUNT 192 to the first FIFO-level drop (the engine started)
	u32 flags;       // bit 0: idle wait timed out, 1: anchor (VCOUNT 192) wait timed out, 2: FIFO not empty or
	                 // too many writes before the burst (run skipped), 3: engine not idle at the start (skipped),
	                 // 4: RK_POLL0 timed out, 5: H_QUEUE anchored at VCOUNT 192 (level 0: nothing to see drop),
	                 // 6: the level-drop wait timed out
} Rd;

// H_NOW: writes from idle, then the access at once. H_QUEUE: SWAP_BUFFERS at VCOUNT 184, the writes queue behind
// it, the access right after the FIFO level first drops once VCOUNT turned 192 (the engine started at VBlank: the
// first command after the SWAP left the FIFO; gxtest's D anchor), or at VCOUNT 192 when the writes all fit in the
// 4-entry PIPE (level 0). H_PENDING: SWAP_BUFFERS at VCOUNT
// 191, the writes, the access at once (the engine is held by the SWAP until VBlank).
void gr_run(const Wr* w, int nw, int hold, int kind, u32 addr, Rd* r);
