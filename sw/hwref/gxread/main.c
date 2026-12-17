// gxread (docs/hw-reference.md "gxread"): how long the ARM9 waits when it reads a geometry result register while
// the geometry engine is busy, and what value it gets (geometry session; core-vs-ds: the core's register-file reads
// wait for the lagging engine, 102-541 clk on average, KH kill's LDMs of CLIPMTX_RESULT ~1,450 clk each).
//
// Already on the DS: gxlatency v4's reads (run 44, 2026-10-31): CLIPMTX/VECMTX word 0 read 0-64 NOPs after a
// MTX_LOAD_4x4 written from idle returned the new value with no extra time (16 ticks with two GXSTAT reads, as
// idle), GXSTAT still busy at delay 0. Open, and asked here: with commands queued ahead of the matrix command, does
// the read wait until (a) the engine is idle, (b) the commands that change the matrix are done, or (c) not at all
// (the value of the moment)? The same for POS_TEST / VEC_TEST results, and BOX_TEST's result (GXSTAT bit 1, busy
// bit 0).
//
// Method (read.itcm.c, ITCM, IRQs off): LDRH TM0; <read>; LDRH TM0 (TM0 = system clock, 33.51 MHz; 1 tick =
// 2 ARM9 cycles). The read is an LDR of one word, or two LDM8s (16 words, as KH), or a GXSTAT bit 0 poll loop.
// Three ways of getting the commands in:
//   now:   from idle, the trigger command written, the read at once;
//   queue: SWAP_BUFFERS at VCOUNT 184, then a backlog of n FIFO entries, the trigger (and a tail of vertices after
//          it) queued behind it; the engine waits for VBlank; the read right after the FIFO level first drops
//          once VCOUNT turned 192 (the engine started: gxtest's D anchor), at VCOUNT 192 if all writes sit in the
//          4-entry PIPE (level 0, flag 0x20; release = ticks from VCOUNT 192 to the drop);
//   pend:  SWAP_BUFFERS at VCOUNT 191, the trigger, the read at once (the engine is held by the SWAP).
// Backlogs with known DS costs (gxtime run 3, system cycles): vtx = whole VTX_16 triangles in an open triangle list
// (27.7 a triangle, 6 entries), idt = MTX_IDENTITY (19.0, 1 entry), m44 = MTX_MULT_4x4 of the identity (65.4 in
// mode 2, 16 entries). Triggers: rot = MTX_MULT_3x3 by a 30-degree rotation about Z (mode 2: changes CLIPMTX and
// VECMTX), trans = MTX_TRANS, m44x = MTX_MULT_4x4 by diag(2, 1, 1, 1), pos/vec = POS_TEST/VEC_TEST at a new point/
// vector, boxin/boxout = BOX_TEST inside (old result 0) / outside (old result 1).
// Each case: REPS runs with the read and REPS reference runs with an empty timer pair at the same place; both
// record the time from the read's place until GXSTAT busy clears (the drain still ahead). Values: the register
// read before the run with the engine idle (old), after it (new), and during (the read): stale or updated.
// Hang-safe: every wait bounded (gxtime's gx_wait/gx_put, read.itcm.c's loops), the FIFO checked empty before each
// burst and at most 240 entries a burst (no store into a full FIFO), the engine idle before every run; each case's
// rows appended when it ends, gxread_v1_progress.txt records "start"/"done" per case: a rerun after a hang skips the
// cases that ran and the one that hung. BOX_TEST never inside an open vertex list (it locked the DS before): the
// box cases have no vertex backlog or tail and the setup ends any list first. Tests inside an open list run last.
#include "gxread.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define VERSION "gxread 1"
#define PROGRESS "gxread_v1_progress.txt"
#define CSV "gxread_v1.csv"
#define RUNS "gxread_v1_runs.csv"
#define E 0xFFFFFFFFu

static const u8 s_np[256] = {
	[0x10] = 1, [0x11] = 0, [0x12] = 1, [0x13] = 1, [0x14] = 1, [0x15] = 0,
	[0x16] = 16, [0x17] = 12, [0x18] = 16, [0x19] = 12, [0x1A] = 9,
	[0x1B] = 3, [0x1C] = 3, [0x20] = 1, [0x21] = 1, [0x22] = 1, [0x23] = 2,
	[0x24] = 1, [0x25] = 1, [0x26] = 1, [0x27] = 1, [0x28] = 1, [0x29] = 1,
	[0x2A] = 1, [0x2B] = 1, [0x30] = 1, [0x31] = 1, [0x32] = 1, [0x33] = 1,
	[0x34] = 32, [0x40] = 1, [0x41] = 0, [0x50] = 1, [0x60] = 1,
	[0x70] = 3, [0x71] = 2, [0x72] = 1,
};

#define XY(x, y) (((u32)(x) & 0xFFFF) | ((u32)(y) << 16))
#define P10(x, y, z) (((u32)(x) & 0x3FF) | (((u32)(y) & 0x3FF) << 10) | (((u32)(z) & 0x3FF) << 20))
#define Q 0x400
#define V16(x, y, z) 0x23, XY(x, y), (u32)(z)
#define L(...) (const u32[]){ __VA_ARGS__, E }

// Registers
#define A_GXSTAT 0x04000600u
#define A_POS    0x04000620u
#define A_VECR   0x04000630u
#define A_CLIP   0x04000640u
#define A_VEC    0x04000680u
#define A_VCOUNT 0x04000004u   // DISPSTAT/VCOUNT: a plain I/O read, the control

// Setup, written directly from idle before every run: no open list, projection = scale 0.5 (so the clip matrix
// is not the position matrix), position/vector/texture = identity, mode 2 (position & vector), then a POS_TEST
// and a VEC_TEST at the "old" inputs. Old CLIPMTX[0] 0x800, [12] 0; VECMTX[0] 0x1000; POS_RESULT x 0x200;
// VEC_RESULT x 0x0FF8 (read with LDRH: melonDS answers a 32-bit read there with 0).
static const u32 SETUP[] = {
	0x41, 0x10, 0, 0x15, 0x1B, 0x800, 0x800, 0x800, 0x10, 3, 0x15, 0x10, 1, 0x15, 0x10, 2, 0x15,
	0x60, 0 | (0 << 8) | (255 << 16) | (191u << 24), 0x29, 0x001F00C0, 0x2A, 0, 0x20, 0x7FFF,
	0x71, XY(0x400, 0), 0, 0x72, P10(511, 0, 0),
	E,
};
// BOX_TEST boxes: inside (0..0.25 cube) and outside (x 3..3.25).
#define BOX_IN  0x70, XY(0, 0), XY(0, Q), XY(Q, Q)
#define BOX_OUT 0x70, XY(0x3000, 0), XY(0, Q), XY(Q, Q)

// Backlog kinds
enum { B_NONE, B_VTX, B_IDT, B_M44 };
static const char* const s_bname[] = { "none", "vtx", "idt", "m44" };
// Triggers
enum { T_NONE, T_ROT, T_TRANS, T_M44X, T_POS, T_VEC, T_BOXIN, T_BOXOUT };
static const char* const s_tname[] = { "none", "rot", "trans", "m44x", "pos", "vec", "boxin", "boxout" };
// cos 30 = 0.8660 (0xDDB), sin 30 = 0.5 (0x800)
static const u32* const s_trig[] = {
	NULL,
	L(0x1A, 0xDDB, 0x800, 0, (u32)-0x800, 0xDDB, 0, 0, 0, 0x1000),
	L(0x1C, 0x400, 0x200, 0),
	L(0x18, 0x2000, 0, 0, 0, 0, 0x1000, 0, 0, 0, 0, 0x1000, 0, 0, 0, 0, 0x1000),
	L(0x71, XY(0x200, 0x400), 0),
	L(0x72, P10(256, 511, 0)),
	L(BOX_IN),
	L(BOX_OUT),
};

typedef struct {
	const char* name;
	u8 hold;    // H_NOW / H_QUEUE / H_PENDING
	u8 back;    // backlog kind
	u16 n;      // backlog FIFO entries asked (vtx: whole triangles, m44: whole commands; the actual count is logged)
	u8 trig;
	u8 tail;    // vertex FIFO entries after the trigger (whole triangles), in the open list
	u8 kind;    // RK_*
	u32 addr;
} Case;

#define C(nm, h, b, n, t, tl, k, a) { nm, h, b, n, t, tl, k, a }
// In run order: idle controls, one command from idle, queued matrix cases, the SWAP-pending case, test results
// with a matrix backlog, BOX_TEST, and last the tests inside an open vertex list.
static const Case s_cases[] = {
	// 1. idle engine: the read's own cost (the controls every stall is taken against)
	C("idle_none",       H_NOW, B_NONE, 0, T_NONE, 0, RK_NONE, 0),
	C("idle_vcount",     H_NOW, B_NONE, 0, T_NONE, 0, RK_LDR, A_VCOUNT),
	C("idle_gxstat",     H_NOW, B_NONE, 0, T_NONE, 0, RK_LDR, A_GXSTAT),
	C("idle_clip0",      H_NOW, B_NONE, 0, T_NONE, 0, RK_LDR, A_CLIP),
	C("idle_clip15",     H_NOW, B_NONE, 0, T_NONE, 0, RK_LDR, A_CLIP + 60),
	C("idle_clip_ldm16", H_NOW, B_NONE, 0, T_NONE, 0, RK_LDM16, A_CLIP),
	C("idle_vec0",       H_NOW, B_NONE, 0, T_NONE, 0, RK_LDR, A_VEC),
	C("idle_vec8",       H_NOW, B_NONE, 0, T_NONE, 0, RK_LDR, A_VEC + 32),
	C("idle_pos0",       H_NOW, B_NONE, 0, T_NONE, 0, RK_LDR, A_POS),
	C("idle_vecres",     H_NOW, B_NONE, 0, T_NONE, 0, RK_LDRH, A_VECR),
	C("idle_poll0",      H_NOW, B_NONE, 0, T_NONE, 0, RK_POLL0, 0),
	// 2. one matrix / test command written from idle, the read at once
	C("now_rot_clip0",   H_NOW, B_NONE, 0, T_ROT, 0, RK_LDR, A_CLIP),
	C("now_rot_ldm16",   H_NOW, B_NONE, 0, T_ROT, 0, RK_LDM16, A_CLIP),
	C("now_rot_vec0",    H_NOW, B_NONE, 0, T_ROT, 0, RK_LDR, A_VEC),
	C("now_trans_clip12", H_NOW, B_NONE, 0, T_TRANS, 0, RK_LDR, A_CLIP + 48),
	C("now_m44x_clip0",  H_NOW, B_NONE, 0, T_M44X, 0, RK_LDR, A_CLIP),
	C("now_m44x_vec0",   H_NOW, B_NONE, 0, T_M44X, 0, RK_LDR, A_VEC),
	C("now_pos",         H_NOW, B_NONE, 0, T_POS, 0, RK_LDR, A_POS),
	C("now_vec",         H_NOW, B_NONE, 0, T_VEC, 0, RK_LDRH, A_VECR),
	// 3. backlog of n entries queued, then the matrix command, then the read
#define QM(b, n) \
	C("q_" #b #n "_rot_clip0", H_QUEUE, B_##b, n, T_ROT, 0, RK_LDR, A_CLIP), \
	C("q_" #b #n "_rot_ldm16", H_QUEUE, B_##b, n, T_ROT, 0, RK_LDM16, A_CLIP), \
	C("q_" #b #n "_rot_vec0",  H_QUEUE, B_##b, n, T_ROT, 0, RK_LDR, A_VEC)
	QM(IDT, 0), QM(IDT, 8), QM(IDT, 32), QM(IDT, 64), QM(IDT, 128), QM(IDT, 200),
	QM(VTX, 8), QM(VTX, 32), QM(VTX, 64), QM(VTX, 128), QM(VTX, 200),
	C("q_M4464_rot_clip0",  H_QUEUE, B_M44, 64, T_ROT, 0, RK_LDR, A_CLIP),
	C("q_M44200_rot_clip0", H_QUEUE, B_M44, 200, T_ROT, 0, RK_LDR, A_CLIP),
	// matrix commands after the trigger are not vertices: the trigger then vertices (does the read wait for them?)
	C("q_tail36_rot_clip0",  H_QUEUE, B_NONE, 0, T_ROT, 36, RK_LDR, A_CLIP),
	C("q_tail120_rot_clip0", H_QUEUE, B_NONE, 0, T_ROT, 120, RK_LDR, A_CLIP),
	C("q_tail198_rot_clip0", H_QUEUE, B_NONE, 0, T_ROT, 198, RK_LDR, A_CLIP),
	C("q_tail120_rot_vec0",  H_QUEUE, B_NONE, 0, T_ROT, 120, RK_LDR, A_VEC),
	C("q_tail120_rot_ldm16", H_QUEUE, B_NONE, 0, T_ROT, 120, RK_LDM16, A_CLIP),
	C("q_IDT64_tail120_rot_clip0", H_QUEUE, B_IDT, 64, T_ROT, 120, RK_LDR, A_CLIP),
	// a busy engine with nothing that changes the matrix
	C("q_VTX64_none_clip0",  H_QUEUE, B_VTX, 64, T_NONE, 0, RK_LDR, A_CLIP),
	C("q_VTX200_none_clip0", H_QUEUE, B_VTX, 200, T_NONE, 0, RK_LDR, A_CLIP),
	C("q_IDT200_none_clip0", H_QUEUE, B_IDT, 200, T_NONE, 0, RK_LDR, A_CLIP),
	C("q_VTX200_none_gxstat", H_QUEUE, B_VTX, 200, T_NONE, 0, RK_LDR, A_GXSTAT),
	// the engine held by a pending SWAP_BUFFERS (until VBlank, at most ~2 lines)
	C("pend_rot_clip0",  H_PENDING, B_NONE, 0, T_ROT, 0, RK_LDR, A_CLIP),
	C("pend_rot_vec0",   H_PENDING, B_NONE, 0, T_ROT, 0, RK_LDR, A_VEC),
	C("pend_none_clip0", H_PENDING, B_NONE, 0, T_NONE, 0, RK_LDR, A_CLIP),
	// 4. POS_TEST / VEC_TEST behind a matrix backlog
#define QT(n) \
	C("q_IDT" #n "_pos", H_QUEUE, B_IDT, n, T_POS, 0, RK_LDR, A_POS), \
	C("q_IDT" #n "_vec", H_QUEUE, B_IDT, n, T_VEC, 0, RK_LDRH, A_VECR)
	QT(0), QT(8), QT(32), QT(64), QT(128), QT(200),
	// BOX_TEST behind a matrix backlog (never in a vertex list): a direct GXSTAT read, and the bit 0 poll loop
#define QB(n) \
	C("q_IDT" #n "_boxin_gxstat", H_QUEUE, B_IDT, n, T_BOXIN, 0, RK_LDR, A_GXSTAT), \
	C("q_IDT" #n "_boxin_poll",   H_QUEUE, B_IDT, n, T_BOXIN, 0, RK_POLL0, 0)
	C("now_boxin_gxstat", H_NOW, B_NONE, 0, T_BOXIN, 0, RK_LDR, A_GXSTAT),
	C("now_boxin_poll",   H_NOW, B_NONE, 0, T_BOXIN, 0, RK_POLL0, 0),
	C("now_boxout_poll",  H_NOW, B_NONE, 0, T_BOXOUT, 0, RK_POLL0, 0),
	QB(0), QB(8), QB(32), QB(64), QB(128), QB(200),
	C("q_IDT0_boxout_poll",   H_QUEUE, B_IDT, 0, T_BOXOUT, 0, RK_POLL0, 0),
	C("q_IDT200_boxout_poll", H_QUEUE, B_IDT, 200, T_BOXOUT, 0, RK_POLL0, 0),
	// last: POS_TEST / VEC_TEST behind vertices, inside the open list (as gxtest's vtx_pos / vtx_vec, run on the DS)
	C("q_VTX32_pos",  H_QUEUE, B_VTX, 32, T_POS, 0, RK_LDR, A_POS),
	C("q_VTX200_pos", H_QUEUE, B_VTX, 200, T_POS, 0, RK_LDR, A_POS),
	C("q_VTX32_vec",  H_QUEUE, B_VTX, 32, T_VEC, 0, RK_LDRH, A_VECR),
	C("q_VTX200_vec", H_QUEUE, B_VTX, 200, T_VEC, 0, RK_LDRH, A_VECR),
};
#define NCASES (int)(sizeof s_cases / sizeof s_cases[0])
#define REPS 3

static Wr s_run[256];
static int s_nrun;

static void emit(const u32* l)
{
	while (l && *l != E) {
		u32 cmd = *l++;
		int np = s_np[cmd];
		vu32* port = GXPORT(cmd);
		if (s_nrun + (np ? np : 1) > (int)(sizeof s_run / sizeof s_run[0])) { g_dropped++; return; }
		if (np == 0) s_run[s_nrun++] = (Wr){ port, 0 };
		for (int i = 0; i < np; i++) s_run[s_nrun++] = (Wr){ port, *l++ };
	}
}

static const u32* const TRI = L(V16(0, 0, 0), V16(Q, 0, 0), V16(0, Q, 0));
static const u32* const IDT = L(0x15);
static const u32* const M44 = L(0x18, 0x1000, 0, 0, 0, 0, 0x1000, 0, 0, 0, 0, 0x1000, 0, 0, 0, 0, 0x1000);

// The run's writes: BEGIN (when vertices follow), backlog, trigger, tail. Returns the backlog's actual entries.
static int build(const Case* c)
{
	s_nrun = 0;
	if (c->back == B_VTX || c->tail) emit(L(0x40, 0));
	int b0 = s_nrun;
	if (c->back == B_VTX) for (int i = 0; i + 6 <= c->n; i += 6) emit(TRI);
	if (c->back == B_IDT) for (int i = 0; i < c->n; i++) emit(IDT);
	if (c->back == B_M44) for (int i = 0; i + 16 <= c->n; i += 16) emit(M44);
	int nb = s_nrun - b0;
	emit(s_trig[c->trig]);
	for (int i = 0; i + 6 <= c->tail; i += 6) emit(TRI);
	return nb;
}

static const char* s_cur = "";
void gx_note_timeout(void)
{
	iprintf("\x1b[12;0HTIMEOUT in %-18s\n gxstat=%08lx resets=%lu fail=%lu ", s_cur,
	        (unsigned long)g_timeout_gxstat, (unsigned long)g_resets, (unsigned long)g_reset_fail);
}

// Setup from idle, written with gxtime's gx_put (never into a full FIFO), then drained (bounded).
static void setup(const Case* c)
{
	s_nrun = 0;
	emit(SETUP);
	if (c->trig == T_BOXIN) emit(L(BOX_OUT));     // old BOX_TEST result 0
	if (c->trig == T_BOXOUT) emit(L(BOX_IN));     // old result 1
	for (int i = 0; i < s_nrun; i++) gx_put(s_run[i].a, s_run[i].v);
	gx_wait(GXSTAT_BUSY | 1);
	R_GXSTAT = 1u << 15;  // ack a matrix stack error
}

// The register's value(s) with the engine idle (old before a run, new after it).
static void snap(const Case* c, u32* v)
{
	for (int i = 0; i < 16; i++) v[i] = 0;
	if (c->kind == RK_LDM16) for (int i = 0; i < 16; i++) v[i] = REG32(c->addr + 4 * i);
	else if (c->kind == RK_LDR) v[0] = REG32(c->addr);
	else if (c->kind == RK_LDRH) v[0] = REG16(c->addr);
	else if (c->kind == RK_POLL0) v[0] = R_GXSTAT;
}

static int cmp_u32(const void* a, const void* b)
{
	u32 x = *(const u32*)a, y = *(const u32*)b;
	return x < y ? -1 : x > y;
}

// Value class of a read: N (new), O (old), S (old = new: can't tell), X (neither). GXSTAT: bit 1 (BOX_TEST
// result) only. LDM16: by word 0 (all 16 words are counted in the row).
static char vclass(const Case* c, u32 got, u32 o, u32 n)
{
	if (c->addr == A_GXSTAT || c->kind == RK_POLL0) { got = got >> 1 & 1; o = o >> 1 & 1; n = n >> 1 & 1; }
	if (o == n) return got == n ? 'S' : 'X';
	return got == n ? 'N' : got == o ? 'O' : 'X';
}

static Buf s_rows;

static bool run_case(const Case* c, int k)
{
	char key[48];
	snprintf(key, sizeof key, "gxread1_%s", c->name);
	if (!hw_step_begin(PROGRESS, key)) return true;   // ran before (or hung there): skipped
	iprintf("\x1b[10;0H%2d/%d %-24s", k + 1, NCASES, c->name);
	s_cur = c->name;
	u32 to0 = g_timeouts, rs0 = g_resets, dr0 = g_dropped;
	// BOX_TEST never inside an open vertex list
	bool box = c->trig == T_BOXIN || c->trig == T_BOXOUT;
	if (box && (c->back == B_VTX || c->tail)) { hw_step_done(PROGRESS, key); return true; }
	u32 rd[REPS], rf[REPS], ia[REPS], ir[REPS], flags = 0, nw = 0, nb = 0, vcmax = 0, lvmax = 0, oldv = 0, newv = 0;
	u32 st_after0 = 0, relmin = ~0u, lev0 = 0;
	char cls[REPS + 1] = { 0 };
	int ldm_new = 16, ldm_old = 16;
	for (int r = 0; r < REPS; r++) {
		Rd x;
		u32 o[16], n[16];
		// the read
		setup(c);
		snap(c, o);
		nb = build(c);
		nw = s_nrun;
		gr_run(s_run, s_nrun, c->hold, c->kind, c->addr, &x);
		snap(c, n);
		rd[r] = x.fine;
		if (x.release < relmin) relmin = x.release;
		lev0 = x.level0;
		ia[r] = x.idle;
		flags |= x.flags;
		if (c->hold == H_QUEUE && x.vc_writes >= 192) flags |= 1u << 8;
		if (x.vc_writes != 0xFFFF && x.vc_writes > vcmax) vcmax = x.vc_writes;
		u32 got = c->kind == RK_POLL0 ? x.v[1] : x.v[0];
		cls[r] = vclass(c, got, o[0], n[0]);
		if (!r) { oldv = o[0]; newv = n[0]; st_after0 = x.st_after; }
		if (c->kind == RK_LDM16) {
			int cn = 0, co = 0;
			for (int i = 0; i < 16; i++) { cn += x.v[i] == n[i]; co += x.v[i] == o[i]; }
			if (cn < ldm_new) ldm_new = cn;
			if (co < ldm_old) ldm_old = co;
		}
		buf_printf(&s_rows, "%s,%d,read,%lu,%lu,%lu,%08lx,%08lx,%08lx,%08lx,%08lx,%08lx,%lu,%lu,%lu,%lu,%lx\n", c->name, r,
		           (unsigned long)x.fine, (unsigned long)x.coarse, (unsigned long)x.idle, (unsigned long)o[0],
		           (unsigned long)x.v[0], (unsigned long)(c->kind == RK_POLL0 ? x.v[1] : x.v[15]),
		           (unsigned long)n[0], (unsigned long)x.st_after, (unsigned long)x.st_end,
		           (unsigned long)x.vc_writes, (unsigned long)x.level0, (unsigned long)x.release,
		           (unsigned long)(c->kind == RK_POLL0 ? x.v[2] : 0), (unsigned long)x.flags);
		// the reference: the same writes, an empty timer pair at the read's place
		setup(c);
		build(c);
		gr_run(s_run, s_nrun, c->hold, RK_NONE, 0, &x);
		rf[r] = x.fine;
		ir[r] = x.idle;
		flags |= x.flags;
		u32 lv = GXSTAT_LEVEL(x.st_after);
		if (lv > lvmax) lvmax = lv;
		buf_printf(&s_rows, "%s,%d,ref,%lu,%lu,%lu,0,0,0,0,%08lx,%08lx,%lu,%lu,%lu,0,%lx\n", c->name, r,
		           (unsigned long)x.fine, (unsigned long)x.coarse, (unsigned long)x.idle,
		           (unsigned long)x.st_after, (unsigned long)x.st_end, (unsigned long)x.vc_writes,
		           (unsigned long)x.level0, (unsigned long)x.release, (unsigned long)x.flags);
	}
	u32 rds[REPS], ias[REPS], irs[REPS];
	memcpy(rds, rd, sizeof rd); memcpy(ias, ia, sizeof ia); memcpy(irs, ir, sizeof ir);
	qsort(rds, REPS, sizeof rds[0], cmp_u32);
	qsort(ias, REPS, sizeof ias[0], cmp_u32);
	qsort(irs, REPS, sizeof irs[0], cmp_u32);
	u32 rfmin = rf[0];
	for (int r = 1; r < REPS; r++) if (rf[r] < rfmin) rfmin = rf[r];
	if (c->kind != RK_LDM16) ldm_new = ldm_old = -1;
	Buf row = {0};
	buf_printf(&row, "%s,%d,%s,%d,%lu,%lu,%s,%d,%d,%08lx,%lu,%lu/%lu/%lu,%lu,%lu,%lu/%lu/%lu,%s,%08lx,%08lx,%d,%d,%08lx,"
	                 "%lu,%lu,%lu,%lu,%lx,%lu,%lu,%lu\n",
	           c->name, c->hold, s_bname[c->back], c->n, (unsigned long)nb, (unsigned long)nw, s_tname[c->trig],
	           c->tail, c->kind, (unsigned long)c->addr, (unsigned long)rds[0], (unsigned long)rd[0],
	           (unsigned long)rd[1], (unsigned long)rd[2], (unsigned long)rfmin, (unsigned long)irs[0],
	           (unsigned long)ia[0], (unsigned long)ia[1], (unsigned long)ia[2], cls, (unsigned long)oldv,
	           (unsigned long)newv, ldm_new, ldm_old, (unsigned long)st_after0, (unsigned long)vcmax,
	           (unsigned long)lvmax, (unsigned long)lev0, (unsigned long)(c->hold == H_QUEUE ? relmin : 0), (unsigned long)flags, (unsigned long)(g_timeouts - to0),
	           (unsigned long)(g_resets - rs0), (unsigned long)(g_dropped - dr0));
	bool ok = buf_append(&row, CSV);
	ok = buf_append(&s_rows, RUNS) && ok;
	ok = hw_step_done(PROGRESS, key) && ok;
	// a timed-out wait leaves the engine in an unknown state: stop, the rest runs on a restart
	return ok && g_timeouts == to0 && g_reset_fail == 0 && !(flags & 0x5F);
}

int main(void)
{
	hw_init(VERSION " - GX result reads");
	videoSetMode(MODE_0_3D);
	R_DISP3DCNT = 0;
	R_GXSTAT = 1u << 15;
	hw_csv_header(CSV, "case,hold,backlog,n,backlog_entries,writes,trigger,tail,kind,addr,read_min,read_all,"
	                   "ref_min,ref_idle_min,read_idle_all,class,old0,new0,ldm_new_words,ldm_old_words,"
	                   "gxstat_after_read,vcount_writes_max,ref_level_max,level0,release_min,flags,timeouts,resets,dropped\n");
	hw_csv_header(RUNS, "case,rep,run,fine,coarse,idle,old0,v0,v15,new0,gxstat_after,gxstat_end,vcount_writes,"
	                    "level0,release,poll_iters,flags\n");
	Buf info = {0};
	buf_printf(&info, "%s\nbuilt %s %s\n", VERSION, __DATE__, __TIME__);
	buf_printf(&info, "clock: TM0 (+TM1 cascade for wraps), 33513982 Hz (1 tick = 1 system cycle = 2 ARM9 cycles)\n");
	buf_printf(&info, "cases %d; reps %d (read and reference runs); FIFO entries per run <= 240\n", NCASES, REPS);
	int k = 0;
	for (; k < NCASES; k++)
		if (!run_case(&s_cases[k], k)) break;
	buf_printf(&info, "%s: stopped after %d of %d cases; timeouts %lu resets %lu failed %lu dropped %lu\n",
	           k == NCASES ? "complete" : "INCOMPLETE", k, NCASES, (unsigned long)g_timeouts,
	           (unsigned long)g_resets, (unsigned long)g_reset_fail, (unsigned long)g_dropped);
	buf_append(&info, "gxread_v1_info.txt");
	if (k < NCASES) hw_status("stopped at %s: restart to go on", s_cases[k].name);
	hw_done();
}
