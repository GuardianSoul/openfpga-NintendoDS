// stress3d (docs/hw-reference.md "stress3d"; the maintainer 2026-11-27: worst-case 3D scenes at the DS's limits, run on
// the DS and on the Pocket, as the benchmark for full speed and no line artefacts).
//
// Each scene is one display list. Measured per scene:
//   t_geom      cycles (33.513982 MHz) from the start of a DMA1 GX FIFO transfer of the packed list (4 commands
//               a word, as games send it) until the DMA is done and GXSTAT busy clears: the geometry engine's
//               time for the list. Over 559,240 (one frame) the game could not submit it every frame.
//               (v2: v1 timed a C loop of single writes, mostly CPU time.)
//   polys/verts RAM_COUNT read once it is stable (the Pocket's engine runs behind the busy model, R219).
//   underflow   DISP3DCNT bit 12 over the frame after the swap: a late (missing) 3D line.
//   rdlines_min RDLINES_COUNT low over that frame (polled): render lead left; 0 with underflow = lines missed.
// Families (levels up to the DS's limits):
//   geo   small lit triangles, 256..2048 (the polygon RAM limit), with NORMAL and one light: geometry-bound.
//   clip  the same with half of them crossing the screen edges: clipping cost.
//   tex   full-width strips, each a different 64x64 direct-colour texture, sampled every 8th texel: texture-cache
//         bound (scattered texels across 128 KiB).
//   pal   the same with 16-colour textures, each strip its own palette: palette-bound.
//   fill  full-screen translucent quads stacked: fill and blend bound.
//   combo 1,024 lit textured triangles plus 16 translucent full-screen quads: a game-like worst mix.
// stress3d.csv: scene,family,n,t_geom,t_engine,polys,verts,underflow,rdlines_min,gx_timeouts
// (the Pocket core reads RDLINES_COUNT as a constant 46 and never sets underflow: its late lines need a diag card)
// Hang-safe: gxplay's bounded writes and waits, a scene stops at its first timed-out write, one row appended per
// scene, stress3d_progress.txt (hw_step_*) skips finished scenes and the one that hung.
#include "../common/gxplay.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define VERSION "stress3d 3"
#define PROGRESS "stress3d_v3_progress.txt"
#define R_RDLINES REG16(0x04000320)
#define F1 4096
#define FRAME_CYC 559240u

typedef struct { const char* name; const char* family; int n; } Scene;
static const Scene s_scenes[] = {
	{ "geo256", "geo", 256 }, { "geo512", "geo", 512 }, { "geo1024", "geo", 1024 }, { "geo2048", "geo", 2048 },
	{ "clip512", "clip", 512 }, { "clip1024", "clip", 1024 },
	{ "tex8", "tex", 8 }, { "tex24", "tex", 24 }, { "tex48", "tex", 48 },
	{ "pal8", "pal", 8 }, { "pal24", "pal", 24 }, { "pal48", "pal", 48 },
	{ "fill8", "fill", 8 }, { "fill16", "fill", 16 }, { "fill32", "fill", 32 },
	{ "combo", "combo", 1024 },
};
#define NSCENES (int)(sizeof s_scenes / sizeof s_scenes[0])


// The scene's list is recorded, packed 4 commands a word and sent by DMA1 in GX FIFO mode (gxburst's method).
#define MAXC 20000
#define MAXP 60000
static u8 s_c[MAXC], s_np[MAXC];
static u32 s_p[MAXP], s_w[MAXC / 4 + MAXP + 8] __attribute__((aligned(32)));
static int s_nc, s_npar;
static bool s_vhalf, s_over;
static void put(u8 cmd, u32 p)
{
	if (cmd == 0x23 && s_vhalf) { if (s_npar < MAXP) s_p[s_npar++] = p; s_np[s_nc - 1] = 2; s_vhalf = false; return; }
	if (s_nc >= MAXC || s_npar >= MAXP - 2) { s_over = true; return; }
	int np = (cmd == 0x41 || cmd == 0x15 || cmd == 0x11) ? 0 : 1;
	s_c[s_nc] = cmd; s_np[s_nc++] = (u8)np;
	if (np) s_p[s_npar++] = p;
	s_vhalf = cmd == 0x23;
}
static u32 pack(void)
{
	u32 nw = 0; int pi = 0;
	for (int i = 0; i < s_nc;) {
		u32 h = nw++, cmds = 0; int first = i, n = 0;
		for (; n < 4 && i < s_nc; i++) cmds |= (u32)s_c[i] << (8 * n++);
		s_w[h] = cmds;
		for (int j = first; j < i; j++) for (int q = 0; q < s_np[j]; q++) s_w[nw++] = s_p[pi++];
	}
	return nw;
}
// DMA the list; returns cycles until the DMA is done and the engine idle (0 on a stuck engine, recovered)
static u32 send(u32 words)
{
	DC_FlushRange(s_w, words * 4);
	REG32(0x040000BC) = (u32)s_w;
	REG32(0x040000C0) = 0x04000400;
	u32 t0 = now32();
	REG32(0x040000C4) = (1u << 31) | (1u << 26) | (7u << 27) | (2u << 21) | words;
	for (;;) {
		u32 t = now32() - t0;
		bool dma = REG32(0x040000C4) >> 31, busy = R_GXSTAT & GXSTAT_BUSY;
		if (!dma && !busy) return t;
		if (t > 40u * FRAME_CYC) {                 // 40 frames: a stuck engine
			REG32(0x040000C4) = 0; gxp_timeouts++; R_GXSTAT = 1u << 15; return 0;
		}
	}
}

static s32 fdiv(s32 a, s32 b) { return a >= 0 ? a / b : -((-a + b - 1) / b); }
static void tc(s32 s, s32 t) { put(0x22, ((u32)(s * 16) & 0xFFFF) | ((u32)(t * 16) << 16)); }
static void vtx(s32 px, s32 py, s32 z)
{
	s32 x = (px - 128) * F1 / 128, y = fdiv((96 - py) * F1, 96);
	put(0x23, ((u32)x & 0xFFFF) | ((u32)y << 16));
	put(0x23, (u32)z & 0xFFFF);
}
static void attr(bool light, int alpha, int id)
{
	put(0x29, (light ? 1u : 0u) | (3u << 6) | ((u32)alpha << 16) | ((u32)(id & 63) << 24));
}
static void tex_direct(int k)   // the k-th 64x64 direct-colour texture in slot 0 (VRAM A), 8 KiB each, repeat
{
	put(0x2A, (u32)(k * 8192 / 8) | (1u << 16) | (1u << 17) | (3u << 20) | (3u << 23) | (7u << 26));
}
static void tex_pal(int k)      // the k-th 64x64 16-colour texture in slot 1 (VRAM B), 2 KiB each, palette k
{
	put(0x2A, (u32)((128 * 1024 + k * 2048) / 8) | (1u << 16) | (1u << 17) | (3u << 20) | (3u << 23) | (3u << 26));
	put(0x2B, (u32)(k * 32 / 16));   // PLTT_BASE in 16-byte units
}
static void light_setup(void)
{
	put(0x30, 0x7FFF | (0x2108u << 16));           // DIF_AMB: white diffuse, grey ambient
	put(0x31, 0x2108 | (0x0000u << 16));           // SPE_EMI
	put(0x32, (0x1FFu << 20) | (0u << 10) | 0u);   // LIGHT_VECTOR light 0: towards -z
	put(0x33, 0x7FFF);                             // LIGHT_COLOR light 0 white
}

static void tri_field(int n, bool clip, bool textured)
{
	light_setup();
	put(0x40, 0);   // BEGIN triangles
	for (int i = 0; i < n; i++) {
		int x = (13 * i) % 250, y = (7 * i) % 186;
		if (clip && (i & 1)) { x = (i & 2) ? -4 : 252; y = (i & 4) ? -3 : 189; }
		s32 z = 0xE00 - (s32)((s64)i * 0x1C00 / (n + 1));
		attr(true, 31, i);
		if (textured && (i % 16) == 0) tex_direct(i / 16 % 16);
		put(0x21, (u32)(0x1FF << 20));           // NORMAL towards the viewer
		put(0x20, (i * 37) & 0x7FFF);
		if (textured) tc(0, 0);
		vtx(x, y, z);
		if (textured) tc(0, 6);
		vtx(x, y + 6, z);
		if (textured) tc(6, 6);
		vtx(x + 6, y + 6, z);
	}
	put(0x41, 0);
}
static void strips(int n, bool pal)
{
	int h = 192 / (n < 24 ? n : 24);
	put(0x40, 1);   // BEGIN quads
	for (int i = 0; i < n; i++) {
		int y = (i % 24) * h;
		s32 z = 0xE00 - i * 32;
		attr(false, 31, i);
		if (pal) tex_pal(i % 64); else tex_direct(i % 16);
		put(0x20, 0x7FFF);
		tc(i * 3, 0);          vtx(0, y, z);
		tc(i * 3, h * 8);      vtx(0, y + h, z);
		tc(i * 3 + 2048, h * 8); vtx(256, y + h, z);   // 2,048 texels over 256 px: every 8th texel
		tc(i * 3 + 2048, 0);   vtx(256, y, z);
	}
	put(0x41, 0);
}
static void fills(int n, bool textured)
{
	put(0x40, 1);
	for (int i = 0; i < n; i++) {
		s32 z = 0xE00 - i * 48;
		attr(false, 16, i);   // translucent
		if (textured) tex_direct(i % 16);
		put(0x20, (i * 1111) & 0x7FFF);
		tc(0, 0); vtx(0, 0, z); tc(0, 192); vtx(0, 192, z); tc(256, 192); vtx(256, 192, z); tc(256, 0); vtx(256, 0, z);
	}
	put(0x41, 0);
}

static void scene(const Scene* s)
{
	s_nc = s_npar = 0; s_vhalf = s_over = false;
	gxp_reset_geometry();
	put(0x60, 0 | (255u << 16) | (191u << 24));   // VIEWPORT
	put(0x2A, 0);
	if (!strcmp(s->family, "geo")) tri_field(s->n, false, false);
	else if (!strcmp(s->family, "clip")) tri_field(s->n, true, false);
	else if (!strcmp(s->family, "tex")) strips(s->n, false);
	else if (!strcmp(s->family, "pal")) strips(s->n, true);
	else if (!strcmp(s->family, "fill")) fills(s->n, false);
	else { tri_field(1024, false, true); fills(16, true); }
}

// v3: RAM_COUNT once stable, and t_engine: cycles from the DMA start (t_base) to the last change of RAM_COUNT,
// polled every ~64 cycles until it has not changed for 200,000. On the DS the count is final when GXSTAT busy
// clears (t_engine <= t_geom); on the Pocket GXSTAT follows the DS timing model and the engine stores behind it
// (R219), so t_engine is the engine's own time.
static u32 s_t_engine;
static u32 stable_ramcount(u32 t_base)
{
	u32 prev = gxp_ramcount(), last = now32() - t_base, quiet = now32();
	for (;;) {
		u32 rc = gxp_ramcount(), t = now32();
		if (rc != prev) { prev = rc; last = t - t_base; quiet = t; }
		if (t - quiet > 200000 || t - t_base > 40u * FRAME_CYC) break;
	}
	s_t_engine = last;
	return prev;
}

int main(void)
{
	hw_init(VERSION " - 3D worst cases");
	gxp_console_on_h();
	iprintf(VERSION " - 3D worst cases\n\n");
	videoSetMode(MODE_0_3D);
	glInit();
	REG32(0x04000010) = 0;
	// textures: A = slot 0, 16 direct-colour 64x64 (pattern per texture); B = slot 1, 64 16-colour 64x64;
	// E = texture palettes (64 palettes of 16 colours)
	R_VRAMCNT(0) = 0x80; R_VRAMCNT(1) = 0x80; R_VRAMCNT(4) = 0x80;
	for (int i = 0; i < 64 * 1024; i++) ((vu16*)0x06800000)[i] = 0x8000 | (u16)((i * 2654435761u >> 17) & 0x7FFF);
	for (int i = 0; i < 64 * 1024; i++) ((vu16*)0x06820000)[i] = (u16)(i * 40503u);
	for (int i = 0; i < 64 * 16; i++) ((vu16*)0x06880000)[i] = (u16)((i * 977) & 0x7FFF);
	R_VRAMCNT(0) = 0x83;          // A: texture slot 0
	R_VRAMCNT(1) = 0x8B;          // B: texture slot 1
	R_VRAMCNT(4) = 0x83;          // E: texture palette
	R_DISP3DCNT = (1u << 0) | (1u << 3) | (3u << 12);   // textures, alpha blending, ack flags

	if (hw_fat_ok) hw_csv_header("stress3d.csv", "scene,family,n,t_geom,t_engine,polys,verts,underflow,rdlines_min,gx_timeouts\n");
	Buf csv = {0};
	REG32(0x040000C4) = 0;                                              // DMA1 off
	scene(&s_scenes[0]); send(pack()); gxp_swap(0); gxp_swap(0);         // a first list after glInit, unrecorded
	for (int k = 0; k < NSCENES && !gxp_timeouts; k++) {
		const Scene* s = &s_scenes[k];
		if (hw_fat_ok && !hw_step_begin(PROGRESS, s->name)) { hw_status("%-9s skipped", s->name); continue; }
		iprintf("\x1b[4;0H%2d %-10s", k, s->name);
		REG32(0x04000350) = 0x0010 | (31u << 16) | (63u << 24);
		REG16(0x04000354) = 0x7FFF;
		scene(s);
		u32 tb = now32();
		u32 tg = s_over ? 0 : send(pack());
		u32 rc = stable_ramcount(tb);
		gxp_swap(0);
		swiWaitForVBlank();
		R_DISP3DCNT = (R_DISP3DCNT & 0x0FFF) | (1u << 12);   // ack underflow: count the next frame
		swiWaitForVBlank();
		u32 rdl = 63;
		for (u32 tv = now32(); now32() - tv < FRAME_CYC;) { u32 l = R_RDLINES & 63; if (l < rdl) rdl = l; }
		u32 und = (R_DISP3DCNT >> 12) & 1;
		buf_printf(&csv, "%s,%s,%d,%lu,%lu,%lu,%lu,%lu,%lu,%lu\n", s->name, s->family, s->n, (unsigned long)tg, (unsigned long)s_t_engine,
		           (unsigned long)(rc & 0xFFF), (unsigned long)((rc >> 16) & 0x1FFF), (unsigned long)und,
		           (unsigned long)rdl, (unsigned long)gxp_timeouts);
		hw_status("%-9s geom %lu und %lu", s->name, (unsigned long)tg, (unsigned long)und);
		if (hw_fat_ok) { buf_append(&csv, "stress3d.csv"); hw_step_done(PROGRESS, s->name); }
		gxp_reset_geometry(); gxp_swap(0);
	}
	if (!hw_fat_ok) buf_write(&csv, "stress3d.csv");
	Buf info = {0};
	buf_printf(&info, "%s\nbuilt %s %s\nt_geom = cycles from the DMA1 GX FIFO start (packed 4 commands a word) to DMA done and GXSTAT idle (one frame = %u; 0 = list too long or stuck); "
	           "polys/verts = RAM_COUNT once stable; underflow/rdlines_min over the frame after the swap\n"
	           "families: geo/clip lit triangles (clip: half cross the screen edges), tex/pal full-width strips "
	           "sampling every 8th texel of distinct textures/palettes, fill translucent full-screen quads, combo both\n",
	           VERSION, __DATE__, __TIME__, FRAME_CYC);
	buf_write(&info, "stress3d_info.txt");
	hw_done();
}
