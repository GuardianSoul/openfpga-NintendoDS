// busload (docs/hw-reference.md "busload"; the maintainer 2026-11-27: bus contention, like
// openfpga-PlayStation's LOADMIX): how much does the ARM9 slow down when other units use
// memory at the same time, on the DS and on the Pocket?
//
// Kernels (timed with the TM0+TM1 cascade, 33.513982 MHz):
//   miss  2,048 loads 32 bytes apart from a 64 KiB main-RAM buffer after a
//         D-cache flush: each load is one cache-line fill on the bus.
//   vram  4,096 32-bit loads from VRAM bank D (LCDC, uncached).
//   alu   4,096 iterations of register-only work (the control: no bus).
// Loads, each running while every kernel is timed:
//   none     2D only (the console), nothing else.
//   3d8      3D on: 8 textured full-screen quads, texture in VRAM A. The 3D
//            engine re-renders the swapped list every frame by itself.
//   3d32     the same with 32 quads (each pixel drawn 32 times).
//   cap      display capture (BG+3D, 256x192) into VRAM B every frame,
//            re-armed in VBlank.
//   3d32cap  3d32 and cap together.
// The VBlank interrupt runs in every load (it re-arms the capture only in the
// capture loads), so its cost is the same everywhere.
// busload.csv: load,kernel,n,reps,min,max,avg_x100,rdlines_min
// Hang-safe: bounded waits only (gxp_* helpers), no FIFO stores when full,
// one row written per load, busload_progress.txt for restarts (hw_step_*).
#include "../common/gxplay.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define VERSION "busload 1"
#define PROGRESS "busload_progress.txt"
#define R_RDLINES REG16(0x04000320)
#define F1 4096
#define REPS 8

static u32 s_buf[64 * 1024 / 4] __attribute__((aligned(32)));
static volatile u32 s_sink;
static volatile bool s_cap_on;

static void vbl(void)
{
	if (s_cap_on && !(R_DISPCAP & (1u << 31)))
		R_DISPCAP = (1u << 31) | (1u << 16) | (3u << 20);   // enable, VRAM B, 256x192, source A (BG+3D)
}

// ---- kernels ----
static u32 k_miss(void)
{
	DC_FlushRange(s_buf, sizeof s_buf);
	const volatile u32* p = s_buf;
	u32 acc = 0, t0 = now32();
	for (int i = 0; i < 2048; i++) acc += p[i * 8];
	u32 t = now32() - t0;
	s_sink = acc;
	return t;
}
static u32 k_vram(void)
{
	const volatile u32* p = (const volatile u32*)0x06860000;   // bank D, LCDC
	u32 acc = 0, t0 = now32();
	for (int i = 0; i < 4096; i++) acc += p[i];
	u32 t = now32() - t0;
	s_sink = acc;
	return t;
}
static u32 k_alu(void)
{
	u32 a = 1, b = 3, t0 = now32();
	for (int i = 0; i < 4096; i++) { a = a * 5 + b; b ^= a >> 3; }
	u32 t = now32() - t0;
	s_sink = a + b;
	return t;
}

// ---- 3D load ----
static void vtx(s32 px, s32 py, s32 z, s32 s, s32 t)
{
	gxp_put(0x22, ((u32)(s * 16) & 0xFFFF) | ((u32)(t * 16) << 16));   // TEXCOORD, 12.4 texels
	s32 x = (px - 128) * F1 / 128, y = (96 - py) * F1 / 96;
	gxp_put(0x23, ((u32)x & 0xFFFF) | ((u32)y << 16));
	gxp_put(0x23, (u32)z & 0xFFFF);
}
static void scene(int quads)
{
	REG32(0x04000350) = 0x001F | (31u << 16) | (63u << 24);   // clear colour, alpha 31
	REG16(0x04000354) = 0x7FFF;
	gxp_reset_geometry();
	gxp_put(0x60, 0 | (255u << 16) | (191u << 24));            // VIEWPORT full screen
	// TEXIMAGE_PARAM: offset 0, repeat S/T, 64x64, direct colour (format 7)
	gxp_put(0x2A, (1u << 16) | (1u << 17) | (3u << 20) | (3u << 23) | (7u << 26));
	for (int i = 0; i < quads; i++) {
		gxp_put(0x29, (31u << 16) | (3u << 6) | ((u32)(i & 63) << 24));   // opaque, both sides
		gxp_put(0x20, 0x7FFF);
		gxp_put(0x40, 1);                                            // BEGIN quads
		s32 z = 0xE00 - i * 48;
		vtx(0, 0, z, 0, 0); vtx(0, 192, z, 0, 192); vtx(256, 192, z, 256, 192); vtx(256, 0, z, 256, 0);
	}
	gxp_put(0x41, 0);
	gxp_wait_idle();
	gxp_swap(0);
}
static void load_3d(int quads)
{
	R_DISP3DCNT = (1u << 0) | (3u << 12);   // texture mapping on, ack flags
	scene(quads);
	swiWaitForVBlank();
	swiWaitForVBlank();                     // the list is now rendering every frame
}
static void load_off(void)
{
	s_cap_on = false;
	gxp_reset_geometry();
	gxp_swap(0);                            // an empty list: nothing to render
	swiWaitForVBlank();
	swiWaitForVBlank();
}

static void run_load(const char* load, Buf* csv)
{
	if (hw_fat_ok && !hw_step_begin(PROGRESS, load)) { hw_status("%-8s skipped", load); return; }
	static const struct { const char* name; u32 (*fn)(void); int n; } ks[] = {
		{ "miss", k_miss, 2048 }, { "vram", k_vram, 4096 }, { "alu", k_alu, 4096 } };
	u32 rdl = 63;
	for (unsigned k = 0; k < sizeof ks / sizeof ks[0]; k++) {
		u32 mn = ~0u, mx = 0;
		u64 sum = 0;
		ks[k].fn();                                  // warm-up (code into the I-cache)
		for (int r = 0; r < REPS; r++) {
			u32 t = ks[k].fn();
			if (t < mn) mn = t;
			if (t > mx) mx = t;
			sum += t;
			u32 l = R_RDLINES & 63;
			if (l < rdl) rdl = l;
		}
		buf_printf(csv, "%s,%s,%d,%d,%lu,%lu,%lu,%lu\n", load, ks[k].name, ks[k].n, REPS,
		           (unsigned long)mn, (unsigned long)mx, (unsigned long)(sum * 100 / REPS), (unsigned long)rdl);
	}
	hw_status("%-8s done", load);
	if (hw_fat_ok) { buf_append(csv, "busload.csv"); hw_step_done(PROGRESS, load); }
}

int main(void)
{
	hw_init(VERSION " - bus contention");
	gxp_console_on_h();
	iprintf(VERSION " - bus contention\n\n");
	videoSetMode(MODE_0_3D);
	glInit();
	REG32(0x04000010) = 0;
	// VRAM A: a 64x64 direct-colour texture (written through LCDC, then mapped as texture slot 0)
	R_VRAMCNT(0) = 0x80;
	for (int i = 0; i < 64 * 64; i++) ((vu16*)0x06800000)[i] = 0x8000 | (u16)((i * 37) & 0x7FFF);
	R_VRAMCNT(0) = 0x83;
	R_VRAMCNT(1) = 0x80;   // B: LCDC, capture target
	R_VRAMCNT(3) = 0x80;   // D: LCDC, the vram kernel's source
	for (unsigned i = 0; i < sizeof s_buf / 4; i++) s_buf[i] = i * 2654435761u;
	irqSet(IRQ_VBLANK, vbl);
	irqEnable(IRQ_VBLANK);

	Buf csv = {0};
	if (hw_fat_ok) hw_csv_header("busload.csv", "load,kernel,n,reps,min,max,avg_x100,rdlines_min\n");
	else buf_printf(&csv, "load,kernel,n,reps,min,max,avg_x100,rdlines_min\n");

	load_off();                  run_load("none", &csv);
	load_3d(8);                  run_load("3d8", &csv);
	load_3d(32);                 run_load("3d32", &csv);
	load_off(); s_cap_on = true; swiWaitForVBlank(); swiWaitForVBlank();
	                             run_load("cap", &csv);
	load_3d(32); s_cap_on = true; swiWaitForVBlank();
	                             run_load("3d32cap", &csv);
	load_off();

	if (!hw_fat_ok) buf_write(&csv, "busload.csv");
	Buf info = {0};
	buf_printf(&info, "%s\nbuilt %s %s\nkernels: miss = 2048 line fills (stride 32, 64 KiB, after a D-cache flush); "
	           "vram = 4096 LDR from VRAM D (LCDC); alu = 4096 register-only iterations\n"
	           "loads: none; 3d8/3d32 = 8/32 textured full-screen quads re-rendered every frame; "
	           "cap = display capture BG+3D into VRAM B every frame; 3d32cap = both\n"
	           "cycles at 33.513982 MHz; min/max/avg over %d runs after one warm-up; rdlines_min = RDLINES_COUNT low\n",
	           VERSION, __DATE__, __TIME__, REPS);
	buf_write(&info, "busload_info.txt");
	hw_done();
}
