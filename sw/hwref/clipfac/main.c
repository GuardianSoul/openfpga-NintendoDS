// clipfac: how the DS's clipper interpolates attributes (plan-next §21, option C). melonDS (and the core) divide
// every attribute: new = in + (out - in) * num / den, truncated. A DS-style clipper would compute one factor
// f = num / den with P fraction bits and multiply. Colours can't tell the two apart (rules3d clip_col, run 21:
// blue/green exact); 16-bit texture coordinates can.
//
// Flat projection (w = 0x3000, as rules3d): x = (px16 - 2048) * 6, y = (1536 - py16) * 8, so the left plane
// x = -w is px16 = 0 and the top plane y = w is py16 = 0, and a segment from an inside vertex at px16 = a to an
// outside one at a - b clips with num = 6a, den = 6b: factor exactly a / b.
// Cell: an outside vertex O and two inside vertices A, B placed symmetrically, so both new vertices get the same
// texcoord s and the clipped edge (column 0, or row 0) carries it. A 1024 x 8 direct-colour texture encodes
// its own s: texel u = R | G << 5. The captured edge pixel gives u = (s_new >> 4) & 1023.
// Half the cells put the exact result on a texel's first or last sub-step, so a factor that errs either way moves
// the texel. Each model's texel per cell is compiled in (expect.h, tools/hwref/clipfac_expect.py: melonDS drawing
// the panels with that clipper, its rasterizer included): exact division, and one factor of P bits from either
// end (T/t: product truncated toward zero, F/f: floored, R/r: rounded factor).
// clipfac.csv: panel,cell,plane,a,b,s_in,delta,u_ds, then each model's texel. clipfac_info.txt: cells matched.
// Hang-safe: bounded FIFO and capture waits, one progress line per panel (clipfac_v1_steps.txt resumes).
#include "../common/hwref.h"
#include <stdio.h>
#include <string.h>

#define VERSION "clipfac 1"
#define STEPS "clipfac_v1_steps.txt"
#define RGB(r, g, b) ((r) | ((g) << 5) | ((b) << 10))
#define NPANEL 8
#define NCELL 24
static const int s_P[] = { 8, 10, 12, 14, 15, 16, 17, 18, 20, 22, 24, 28, 31 };
#define NP (int)(sizeof s_P / sizeof s_P[0])
#define NMODEL (1 + 6 * NP)            // 0: exact division (melonDS); then T, F, R (factor from the outside vertex,
                                       // melonDS's end) and t, f, r (from the inside one), at each P
static const char s_kinds[] = "TFRtfr";
// expect.h (tools/hwref/clipfac_expect.py): each model's texel at each cell as melonDS draws it with that clipper
// (its rasterizer included, which moves an edge texcoord by +-1 sub-step on some cells), -1 = not drawn
#if __has_include("expect.h")
#include "expect.h"
#define HAVE_EXP 1
#else
#define HAVE_EXP 0
#endif

static u32 s_gx_timeouts;
static void gx(u32 cmd, u32 v)
{
	for (u32 i = 0; GXSTAT_LEVEL(R_GXSTAT) >= 248; i++)
		if (s_gx_timeouts || i > 4000000) { s_gx_timeouts++; return; }
	*GXPORT(cmd) = v;
}
static void vraw(s32 x, s32 y) { gx(0x23, ((u32)x & 0xFFFF) | ((u32)y << 16)); gx(0x23, 0); }
static void vf(int px16, int py16) { vraw((px16 - 2048) * 6, (1536 - py16) * 8); }
static void tc(s32 s) { gx(0x22, (u32)s & 0xFFFF); }

static u32 s_rng = 0x1234567;
static u32 rnd(u32 n) { s_rng = s_rng * 1103515245u + 12345u; return (s_rng >> 8) % n; }

typedef struct { int plane, a, b; s32 s_in, delta; } Cell;
static Cell s_cell[NPANEL][NCELL];

static int u_of(u16 px) { return (px & 31) | (((px >> 5) & 31) << 5); }

static void make_cells(void)
{
	for (int p = 0; p < NPANEL; p++)
		for (int k = 0; k < NCELL; k++) {
			Cell* c = &s_cell[p][k];
			c->plane = p < NPANEL / 2 ? 0 : 1;          // 0: left (column 0), 1: top (row 0)
			int amax = c->plane ? 3000 : 4000, omax = c->plane ? 2500 : 3400;
			for (;;) {
				c->a = 1 + rnd(amax);
				c->b = c->a + 1 + rnd(omax);
				if (3 * c->b < 4 * c->a) continue;                       // a / b <= 3/4: the clipped edge >= 1.5 px
				if (c->b > 1 && (c->b & (c->b - 1)) == 0) continue;     // b a power of two: every model agrees
				if (k & 1) {
					// boundary cell: delta = +-16 b m, so the exact quotient is +-16 a m
					if (c->b > 2047) continue;
					int m = 1 + rnd(2047 / c->b), sg = (k & 2) ? -1 : 1, end = (k >> 2) & 1;
					c->delta = sg * 16 * c->b * m;
					s32 lo = -32768 - (c->delta < 0 ? c->delta : 0), hi = 32767 - (c->delta > 0 ? c->delta : 0);
					if (hi - lo < 64) continue;
					c->s_in = ((lo + (s32)rnd(hi - lo)) & ~15) + (end ? 15 : 0);   // exact on a texel's first or last sub-step
				} else {
					c->delta = (s32)rnd(65535) - 32767;
					s32 lo = -32768 - (c->delta < 0 ? c->delta : 0), hi = 32767 - (c->delta > 0 ? c->delta : 0);
					if (hi <= lo) continue;
					c->s_in = lo + (s32)rnd(hi - lo);
				}
				if (c->s_in < -32768 || c->s_in > 32767 || c->s_in + c->delta < -32768 || c->s_in + c->delta > 32767) continue;
				break;
			}
		}
}

// 1024 x 8 direct colour at slot 0: texel (u, v) = RGB(u & 31, u >> 5, 31) | alpha
static void make_texture(void)
{
	R_VRAMCNT(0) = 0x80;
	for (int v = 0; v < 8; v++)
		for (int u = 0; u < 1024; u++) ((vu16*)0x06800000)[v * 1024 + u] = 0x8000 | RGB(u & 31, u >> 5, 31);
	R_VRAMCNT(0) = 0x83;
}
#define TEXIMG ((0) | (1u << 16) | (1u << 17) | (7u << 20) | (0u << 23) | (7u << 26))   // 1024 x 8, repeat s/t, direct

static void panel(int p)
{
	static const s32 flat[16] = { 0x1000,0,0,0, 0,0x1000,0,0, 0,0,0x1000,0, 0,0,0,0x3000 };
	gx(0x10, 0); for (int i = 0; i < 16; i++) gx(0x16, flat[i]);
	gx(0x10, 3); gx(0x15, 0); gx(0x10, 2); gx(0x15, 0);
	gx(0x29, (31u << 16) | (1u << 24) | (3u << 6));
	gx(0x2A, TEXIMG);
	gx(0x20, 0x7FFF);
	for (int k = 0; k < NCELL; k++) {
		const Cell* c = &s_cell[p][k];
		gx(0x40, 0);
		if (c->plane == 0) {                 // left: band k, rows 8k..8k+7, read at (0, 8k + 4)
			int yc = (8 * k + 4) * 16 + 8;
			tc(c->s_in + c->delta); vf(c->a - c->b, yc);
			tc(c->s_in);            vf(c->a, yc - 48);
			tc(c->s_in);            vf(c->a, yc + 48);
		} else {                             // top: column band k, read at (10k + 5, 0)
			int xc = (10 * k + 5) * 16 + 8;
			tc(c->s_in + c->delta); vf(xc, c->a - c->b);
			tc(c->s_in);            vf(xc - 48, c->a);
			tc(c->s_in);            vf(xc + 48, c->a);
		}
		gx(0x41, 0);
	}
}

static u16 s_cap[256 * 192];
static bool capture(void)
{
	swiWaitForVBlank();
	R_DISPCAP = DCAP_ENABLE | DCAP_MODE(DCAP_MODE_A) | DCAP_SRC_A(DCAP_SRC_A_3DONLY) |
	            DCAP_SIZE(DCAP_SIZE_256x192) | DCAP_BANK(DCAP_BANK_VRAM_B);
	u32 i = 0;
	for (; (R_DISPCAP & DCAP_ENABLE) && i < 20000000; i++) {}
	memcpy(s_cap, (void*)0x06820000, sizeof s_cap);
	return i < 20000000;
}

int main(void)
{
	hw_init(VERSION " - clip interpolation");
	videoSetMode(MODE_0_3D);
	glInit();
	R_VRAMCNT(1) = 0x80;                 // B: LCDC, the capture destination
	make_texture();
	make_cells();
	gx(0x60, 0 | (0 << 8) | (255u << 16) | (191u << 24));
	R_DISP3DCNT = (1u << 0) | (3u << 12);  // textures; ack flags
	REG32(0x04000350) = 0 | (31u << 16) | (63u << 24);   // clear: black, opaque
	REG16(0x04000354) = 0x7FFF;

	static int cells, mmatch[NMODEL];
	Buf csv = {0};
	buf_printf(&csv, "panel,cell,plane,a,b,s_in,delta,u_ds,m_exact");
	for (int kind = 0; kind < 6; kind++) for (int i = 0; i < NP; i++) buf_printf(&csv, ",m_%c%d", s_kinds[kind], s_P[i]);
	buf_printf(&csv, "\n");
	if (hw_fat_ok) { buf_write(&csv, "clipfac.csv"); csv = (Buf){0}; }
	for (int p = 0; p < NPANEL; p++) {
		char key[16]; snprintf(key, sizeof key, "panel%d", p);
		if (hw_fat_ok && !hw_step_begin(STEPS, key)) { hw_status("%s skipped", key); continue; }
		gx(0x50, 0); swiWaitForVBlank();
		panel(p);
		gx(0x50, 0);
		swiWaitForVBlank(); swiWaitForVBlank();
		bool ok = capture();
		char fn[32]; snprintf(fn, sizeof fn, "clipfac_p%d.bin", p);
		hw_write(fn, s_cap, sizeof s_cap);
		for (int k = 0; k < NCELL; k++) {
			const Cell* c = &s_cell[p][k];
			u16 px = c->plane == 0 ? s_cap[(8 * k + 4) * 256] : s_cap[10 * k + 5];
			int u = (ok && (px & 0x7C00) == 0x7C00) ? u_of(px) : -1;   // blue 31: a texel
			buf_printf(&csv, "%d,%d,%d,%d,%d,%ld,%ld,%d", p, k, c->plane, c->a, c->b, (long)c->s_in, (long)c->delta, u);
			cells++;
#if HAVE_EXP
			for (int m = 0; m < NMODEL; m++) { buf_printf(&csv, ",%d", s_exp[m][p][k]); if (u == s_exp[m][p][k]) mmatch[m]++; }
#endif
			buf_printf(&csv, "\n");
		}
		if (hw_fat_ok) { buf_append(&csv, "clipfac.csv"); csv = (Buf){0}; hw_step_done(STEPS, key); }
		hw_status("%s %s", key, ok ? "captured" : "capture timeout");
	}
	if (!hw_fat_ok) buf_write(&csv, "clipfac.csv");
	Buf info = {0};
	buf_printf(&info, "%s\nbuilt %s %s\nexpect.h %s\ngx_timeouts,%lu\ncells,%d\n", VERSION, __DATE__, __TIME__, HAVE_EXP ? "yes" : "no",
	           (unsigned long)s_gx_timeouts, cells);
#if HAVE_EXP
	buf_printf(&info, "raster-exact (melonDS with each clip model), cells matched:\nm_exact,%d\n", mmatch[0]);
	for (int kind = 0; kind < 6; kind++)
		for (int i = 0; i < NP; i++) buf_printf(&info, "m_%c%d,%d\n", s_kinds[kind], s_P[i], mmatch[1 + kind * NP + i]);
#endif
	buf_printf(&info, "(counts are cells whose captured texel matches the model; a rerun after a hang counts only its panels: use clipfac.csv)\n");
	buf_append(&info, "clipfac_info.txt");
	hw_done();
}
