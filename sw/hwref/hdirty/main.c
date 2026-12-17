// hdirty v1 (docs/hw-reference.md "hdirty"; core-vs-ds B18, ds-rules R-pending): does the ARM946E-S D-cache keep a
// dirty bit per half-line (words 0-3, 4-7) and write back only the dirty halves, or does a write-back write the
// whole 32-byte line? Dawn of Sorrow's golem (docs/game-faults.md): a heap header store dirtied one half of a line
// whose other half a card DMA filled; the core wrote the whole line back over the DMA's data.
//
// A case, on one 32-byte line L of a line-aligned buffer the program owns (whole lines, nothing else shares them):
//   1. L's words set to the "old" pattern and cleaned out of the cache (clean + invalidate), so RAM holds "old";
//   2. the ARM9 loads L (a read miss allocates the line) and stores "cpu" words into the dirty half(s);
//   3. DMA3 (immediate, 32-bit, main -> main) copies "dma" words into the other words of L in RAM, behind the
//      cache (the DMA doesn't snoop the cache);
//   4. the action: clean (c7,c10,1), clean + invalidate (c7,c14,1), or eviction (16 lines of the same set read);
//   5. DMA3 copies L from RAM into a readback line (invalidated before and after), then the CPU reads it.
// Kinds: lo = lower half dirty, DMA into words 4-7; hi = upper half dirty, DMA into words 0-3; both = both halves
// dirty (word 0 and word 4 stored), DMA into words 5-7: the control: an upper half that is dirty is written back
// on any write-back cache, so words 5-7 show "old" afterwards on the DS, whichever rule holds. 8 lines a case.
// Per case: lines whose DMA words survived (dma), show "old" (old), and whose CPU words reached RAM (cpu).
// Expected (DMA words surviving / 8):
//                       lo, hi            both (control)
//   half-line dirty     8 (survive)       0 (overwritten)
//   whole-line          0 (overwritten)   0
//   melonDS (no cache)  8                 8   <- melonDS can't tell the rules apart: no cache contents
// The CPU words reach RAM in every case on a write-back cache after clean / clean+invalidate / eviction.
//
// Hang-safe: IRQs off per case, no FIFO, DMA waits bounded (a stuck DMA is recorded and the case ends); results
// appended per case; hdirty_v1_progress.txt: a restart on the same card skips the cases that ended and the one
// that was cut off. Results: hdirty_v1.csv, hdirty_v1_info.txt.
#include "../common/hwref.h"
#include <stdio.h>
#include <string.h>

#define VERSION "hdirty 1"
#define PROGRESS "hdirty_v1_progress.txt"
#define CSV "hdirty_v1.csv"
#define NL 8                      // lines a case
#define DMA_LIMIT 100000u

#define R_DMA3SAD REG32(0x040000D4)
#define R_DMA3DAD REG32(0x040000D8)
#define R_DMA3CNT REG32(0x040000DC)

#define ARMFN __attribute__((target("arm"), noinline))
ARMFN static void dc_clean_line(u32 a) { __asm__ volatile("mcr p15, 0, %0, c7, c10, 1" :: "r"(a) : "memory"); }
ARMFN static void dc_flush_line(u32 a) { __asm__ volatile("mcr p15, 0, %0, c7, c14, 1" :: "r"(a) : "memory"); }
ARMFN static void dc_inval_line(u32 a) { __asm__ volatile("mcr p15, 0, %0, c7, c6, 1" :: "r"(a) : "memory"); }
ARMFN static void drain_wb(void) { __asm__ volatile("mcr p15, 0, %0, c7, c10, 4" :: "r"(0) : "memory"); }
#define MRC(r) ({ u32 v_; __asm__ __volatile__("mrc p15, 0, %0, " r : "=r"(v_)); v_; })
ARMFN static u32 ctrl_get(void) { return MRC("c1, c0, 0"); }
ARMFN static u32 dcacheable_get(void) { return MRC("c2, c0, 0"); }
ARMFN static u32 bufferable_get(void) { return MRC("c3, c0, 0"); }

// the lines the cases work on (NL lines at a 64-byte stride: different sets), the DMA sources, the readback lines,
// and 16 KiB of lines to read for the evictions; all whole, 32-byte aligned lines
static u32 s_buf[NL * 16] __attribute__((aligned(1024)));
static u32 s_src[NL * 8] __attribute__((aligned(32)));
static u32 s_rb[NL * 8] __attribute__((aligned(32)));
static u32 s_ev[16 * 1024 / 4] __attribute__((aligned(1024)));

static bool dma3(const void* src, void* dst, u32 words)
{
	R_DMA3SAD = (u32)src;
	R_DMA3DAD = (u32)dst;
	R_DMA3CNT = (1u << 31) | (1u << 26) | words;      // enable, immediate, 32-bit, increment both
	for (u32 i = 0; i < DMA_LIMIT; i++)
		if (!(R_DMA3CNT & (1u << 31))) return true;
	R_DMA3CNT = 0;
	return false;
}

static u32* line(int i) { return &s_buf[i * 16]; }   // 64-byte stride

enum { K_LO, K_HI, K_BOTH };
enum { A_CLEAN, A_FLUSH, A_EVICT };
static const char* kname[] = { "lo", "hi", "both" };
static const char* aname[] = { "clean", "flush", "evict" };

static u32 old_w(int i, int w) { return 0x01D00000u | (i << 8) | w; }
static u32 cpu_w(int i, int w) { return 0xC0000000u | (i << 8) | w; }
static u32 dma_w(int i, int w) { return 0xD0000000u | (i << 8) | w; }
// which words the CPU stores and which the DMA writes, per kind
static bool is_cpu(int k, int w) { return k == K_LO ? w == 0 : k == K_HI ? w == 4 : (w == 0 || w == 4); }
static bool is_dma(int k, int w) { return k == K_LO ? w >= 4 : k == K_HI ? w < 4 : w >= 5; }

typedef struct { int dma_ok, dma_old, cpu_ok, dma_fail; u32 first[8]; } Res;

static Res run_case(int k, int act)
{
	Res r = { 0 };
	// sources: DMA words, cleaned to RAM
	for (int i = 0; i < NL; i++)
		for (int w = 0; w < 8; w++) s_src[i * 8 + w] = dma_w(i, w);
	for (int i = 0; i < NL; i++) dc_flush_line((u32)&s_src[i * 8]);
	int irq = enterCriticalSection();
	// 1. RAM holds "old", the line not cached
	for (int i = 0; i < NL; i++) {
		u32* L = line(i);
		for (int w = 0; w < 8; w++) L[w] = old_w(i, w);
		dc_flush_line((u32)L);
	}
	drain_wb();
	for (int i = 0; i < NL; i++) {
		u32* L = line(i);
		// 2. allocate, then store the CPU words
		vu32* V = (vu32*)L;
		(void)V[0];
		for (int w = 0; w < 8; w++) if (is_cpu(k, w)) V[w] = cpu_w(i, w);
		// 3. the DMA into the other words (contiguous: words 4-7, 0-3 or 5-7)
		int w0 = k == K_LO ? 4 : k == K_HI ? 0 : 5, n = k == K_BOTH ? 3 : 4;
		if (!dma3(&s_src[i * 8 + w0], &L[w0], n)) r.dma_fail++;
	}
	// 4. the action
	for (int i = 0; i < NL; i++) {
		u32 a = (u32)line(i);
		if (act == A_CLEAN) dc_clean_line(a);
		else if (act == A_FLUSH) dc_flush_line(a);
		else {
			// 16 lines of the same set (any form up to 8 KiB a way): every way refilled several times over
			vu32* E = (vu32*)s_ev;
			for (int j = 0; j < 16; j++) (void)E[(j * 1024 + (a & 0x3E0)) / 4];
		}
	}
	drain_wb();
	// 5. readback through the DMA (RAM, not the cache)
	for (int i = 0; i < NL; i++) dc_inval_line((u32)&s_rb[i * 8]);
	for (int i = 0; i < NL; i++)
		if (!dma3(line(i), &s_rb[i * 8], 8)) r.dma_fail++;
	for (int i = 0; i < NL; i++) dc_inval_line((u32)&s_rb[i * 8]);
	// leave the lines clean and out of the cache for the next case
	for (int i = 0; i < NL; i++) dc_flush_line((u32)line(i));
	leaveCriticalSection(irq);
	for (int i = 0; i < NL; i++) {
		const u32* R = &s_rb[i * 8];
		bool dok = true, dold = true, cok = true;
		for (int w = 0; w < 8; w++) {
			if (is_dma(k, w)) { dok &= R[w] == dma_w(i, w); dold &= R[w] == old_w(i, w); }
			if (is_cpu(k, w)) cok &= R[w] == cpu_w(i, w);
		}
		r.dma_ok += dok; r.dma_old += dold; r.cpu_ok += cok;
	}
	memcpy(r.first, &s_rb[0], sizeof r.first);
	return r;
}

int main(void)
{
	hw_init(VERSION " - D-cache dirty half-lines");
	char info[320];
	int n = snprintf(info, sizeof info, "%s\nbuilt %s %s\ncp15 control %08lx dcacheable %02lx bufferable %02lx buf %08lx ev %08lx\n",
	                 VERSION, __DATE__, __TIME__, (unsigned long)ctrl_get(), (unsigned long)dcacheable_get(),
	                 (unsigned long)bufferable_get(), (unsigned long)(u32)s_buf, (unsigned long)(u32)s_ev);
	if (hw_fat_ok) {
		hw_write("hdirty_v1_info.txt", info, n);
		hw_csv_header(CSV, "kind,action,lines,dma_survived,dma_old,cpu_in_ram,dma_timeouts,word0,word1,word2,word3,word4,word5,word6,word7\n");
	}
	iprintf("dc %02lx wb %02lx buf %08lx\n", (unsigned long)dcacheable_get(), (unsigned long)bufferable_get(),
	        (unsigned long)(u32)s_buf);
	iprintf("kind  act   dma old cpu\n");
	// control first, then the halves
	static const int korder[] = { K_BOTH, K_LO, K_HI };
	for (int ki = 0; ki < 3; ki++)
		for (int act = 0; act < 3; act++) {
			int k = korder[ki];
			char key[32];
			snprintf(key, sizeof key, "v1_%s_%s", kname[k], aname[act]);
			if (hw_fat_ok && !hw_step_begin(PROGRESS, key)) { iprintf("%-5s %-5s skipped\n", kname[k], aname[act]); continue; }
			Res r = run_case(k, act);
			iprintf("%-5s %-5s %d/8 %d/8 %d/8%s\n", kname[k], aname[act], r.dma_ok, r.dma_old, r.cpu_ok,
			        r.dma_fail ? " DMA!" : "");
			if (hw_fat_ok) {
				char row[256];
				int m = snprintf(row, sizeof row, "%s,%s,%d,%d,%d,%d,%d", kname[k], aname[act], NL, r.dma_ok, r.dma_old,
				                 r.cpu_ok, r.dma_fail);
				for (int w = 0; w < 8; w++) m += snprintf(row + m, sizeof row - m, ",%08lx", (unsigned long)r.first[w]);
				m += snprintf(row + m, sizeof row - m, "\n");
				hw_append(CSV, row, m);
				hw_step_done(PROGRESS, key);
			}
		}
	iprintf("\nhalf-line: lo/hi 8/8, both 0/8\nwhole line: all 0/8\nmelonDS: all 8/8\n");
	hw_done();
}
