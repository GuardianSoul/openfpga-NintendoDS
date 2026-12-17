// gxread's timed run, in ITCM (ARM state): the measured instructions touch only TCM and I/O. IRQs are off while it
// runs. Every wait is bounded; the FIFO is checked empty before the write burst and a burst never exceeds 240
// entries, so no store can meet a full FIFO.
#include "gxread.h"

#define TM0_ADDR 0x04000100u
#define LIM 2000000u
#define FIFO_MAX 240

// LDRH TM0; <access>; LDRH TM0. The access's own time is fine - (the same pair with no access).
static inline u32 t_none(void)
{
	u32 t0, t1;
	__asm__ volatile("ldrh %0, [%2]\n\tldrh %1, [%2]\n\t"
	                 : "=&r"(t0), "=&r"(t1) : "r"(TM0_ADDR) : "memory");
	return (u16)(t1 - t0);
}

static inline u32 t_ldr(u32 a, u32* v)
{
	u32 t0, t1, x;
	__asm__ volatile("ldrh %0, [%3]\n\tldr %1, [%4]\n\tldrh %2, [%3]\n\t"
	                 : "=&r"(t0), "=&r"(x), "=&r"(t1) : "r"(TM0_ADDR), "r"(a) : "memory");
	*v = x;
	return (u16)(t1 - t0);
}

// Two LDM8s with STM8s to DTCM/stack between (KH reads CLIPMTX_RESULT with LDMs).
static inline u32 t_ldm16(u32 a, u32* v)
{
	register u32 src __asm__("r0") = a;
	register u32 dst __asm__("r1") = (u32)v;
	register u32 tm __asm__("r2") = TM0_ADDR;
	register u32 t0 __asm__("r3");
	register u32 t1 __asm__("r12");
	__asm__ volatile("ldrh %0, [%2]\n\t"
	                 "ldmia %3!, {r4-r11}\n\t"
	                 "stmia %4!, {r4-r11}\n\t"
	                 "ldmia %3!, {r4-r11}\n\t"
	                 "stmia %4!, {r4-r11}\n\t"
	                 "ldrh %1, [%2]\n\t"
	                 : "=&r"(t0), "=&r"(t1), "+r"(tm), "+r"(src), "+r"(dst)
	                 :
	                 : "r4", "r5", "r6", "r7", "r8", "r9", "r10", "r11", "memory");
	return (u16)(t1 - t0);
}

static inline u32 t_ldrh(u32 a, u32* v)
{
	u32 t0, t1, x;
	__asm__ volatile("ldrh %0, [%3]\n\tldrh %1, [%4]\n\tldrh %2, [%3]\n\t"
	                 : "=&r"(t0), "=&r"(x), "=&r"(t1) : "r"(TM0_ADDR), "r"(a) : "memory");
	*v = x;
	return (u16)(t1 - t0);
}

static inline u32 t_poll0(Rd* r)
{
	u16 t0 = R_TM0;
	u32 s = R_GXSTAT, first = s, n = 0;
	while ((s & 1) && ++n < LIM) s = R_GXSTAT;
	u16 t1 = R_TM0;
	r->v[0] = first;
	r->v[1] = s;
	r->v[2] = n;
	if (n >= LIM) r->flags |= 1u << 4;
	return (u16)(t1 - t0);
}

static void access(int kind, u32 addr, Rd* r)
{
	u32 c0 = now32(), f;
	switch (kind) {
	case RK_LDR:   f = t_ldr(addr, &r->v[0]); break;
	case RK_LDM16: f = t_ldm16(addr, r->v); break;
	case RK_LDRH:  f = t_ldrh(addr, &r->v[0]); break;
	case RK_POLL0: f = t_poll0(r); break;
	default:       f = t_none(); break;
	}
	u32 c1 = now32();
	r->st_after = R_GXSTAT;
	u32 n = 0;
	while ((R_GXSTAT & GXSTAT_BUSY) && ++n < LIM) {}
	u32 c2 = now32();
	r->st_end = R_GXSTAT;
	if (n >= LIM) r->flags |= 1;
	r->coarse = c1 - c0;
	// the 16-bit delta, plus the TM0 wraps the coarse clock shows
	r->fine = f + ((r->coarse - f + 0x8000u) & ~0xFFFFu);
	r->idle = c2 - c0;
}

void gr_run(const Wr* w, int nw, int hold, int kind, u32 addr, Rd* r)
{
	for (int i = 0; i < 16; i++) r->v[i] = 0;
	r->flags = 0;
	r->fine = r->coarse = r->idle = 0;
	r->st_after = r->st_end = 0;
	r->vc_writes = 0xFFFF;
	r->level0 = r->release = 0;
	if (!gx_wait(GXSTAT_BUSY)) { r->flags |= 1u << 3; return; }
	if (nw > FIFO_MAX) { r->flags |= 1u << 2; return; }
	if (hold == H_QUEUE) wait_vcount(184);
	if (hold == H_PENDING) wait_vcount(191);
	ArmIrqState st = armIrqLockByPsr();
	// the FIFO must be empty before the burst (and the engine idle): never more than 240 entries in it
	if (GXSTAT_LEVEL(R_GXSTAT) != 0 || (R_GXSTAT & GXSTAT_BUSY)) {
		armIrqUnlockByPsr(st);
		r->flags |= 1u << 2;
		return;
	}
	if (hold != H_NOW) *GXPORT(0x50) = 0;          // SWAP_BUFFERS: the engine waits for VBlank
	for (int i = 0; i < nw; i++) *w[i].a = w[i].v;
	r->vc_writes = R_VCOUNT;
	if (hold == H_QUEUE) {
		u32 l0 = GXSTAT_LEVEL(R_GXSTAT), n = 0;
		r->level0 = l0;
		while (R_VCOUNT != 192 && ++n < LIM) {}
		if (n >= LIM) r->flags |= 1u << 1;
		u16 tv = R_TM0;
		n = 0;
		if (l0) {
			while (GXSTAT_LEVEL(R_GXSTAT) >= l0 && ++n < LIM) {}
			if (n >= LIM) r->flags |= 1u << 6;
		} else {
			r->flags |= 1u << 5;
		}
		r->release = (u16)(R_TM0 - tv);
	}
	access(kind, addr, r);
	armIrqUnlockByPsr(st);
	if (r->flags & 1) gx_wait(GXSTAT_BUSY);       // recover (bounded) before the next run
}
