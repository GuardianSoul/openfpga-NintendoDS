// scaledoff (docs/hw-reference.md "scaledoff"): does the ARM9 (ARM946E-S) take an extra cycle when a load or store's
// register offset, scaled or not, or its base, was written by the instruction right before? The answer decides
// how the core may shorten its E-stage address path (rel15 ARM9 slack family B: register file -> operand select ->
// shifter -> address adder). The DS rule the core already follows for a register-specified shift amount (R91: ADD
// with a register shift 2 cycles; cputime v3 "add_then_shift_amount") is the model: an operand that goes through
// the shifter may be needed a cycle earlier.
//
// Each kernel repeats 64 copies of a 2- or 3-instruction body per loop iteration; cycles per body =
// (T(n2) - T(n1)) * 2 / ((n2 - n1) * 64), T in TM0+TM1 ticks (33.5 MHz = half the ARM9 clock), best of 5, IRQs
// off (cputime's method). Every body pairs a dependent form with an independent one of the same instructions:
// the dependent one's write is `add rX, rX, #0`, so every address stays r1 (a DTCM word: no cache, no bus, no
// hang), and no loaded value is used. The kernels run from main RAM with the I-cache warm.
// Results: scaledoff.csv (one row appended per case as it is measured), scaledoff_info.txt, and the tb_ds result
// block at 0x023F0000. Each case is a step of scaledoff_progress.txt (hw_step_begin / done), so a rerun after
// a hang continues with the next case.
#include "../common/hwref.h"
#include <stdio.h>
#include <stdlib.h>

#define VERSION "scaledoff 1"
#define K __attribute__((target("arm"), noinline, aligned(32)))
#define R64(s) ".rept 64\n" s "\n.endr\n"
// r1 = the DTCM word, r2 = 0 (the offset register), r3 = 0 (an unrelated register), r4 = 0
#define LOOP(body) \
	__asm__ volatile("mov r1, %1\nmov r2, #0\nmov r3, #0\nmov r4, #0\n1:\n" R64(body) "subs %0, %0, #1\nbne 1b\n" \
	                 : "+r"(n) : "r"(p) : "r0", "r1", "r2", "r3", "r4", "cc", "memory"); return n;

// scaled register offset, LSL #2: the offset written right before / not
K static u32 k_lsl2_dep(u32 n, u32 p)    { LOOP("add r2, r2, #0\nldr r0, [r1, r2, lsl #2]") }
K static u32 k_lsl2_indep(u32 n, u32 p)  { LOOP("add r3, r3, #0\nldr r0, [r1, r2, lsl #2]") }
// LSR #1 (another shift type)
K static u32 k_lsr1_dep(u32 n, u32 p)    { LOOP("add r2, r2, #0\nldr r0, [r1, r2, lsr #1]") }
K static u32 k_lsr1_indep(u32 n, u32 p)  { LOOP("add r3, r3, #0\nldr r0, [r1, r2, lsr #1]") }
// unscaled register offset (LSL #0)
K static u32 k_reg_dep(u32 n, u32 p)     { LOOP("add r2, r2, #0\nldr r0, [r1, r2]") }
K static u32 k_reg_indep(u32 n, u32 p)   { LOOP("add r3, r3, #0\nldr r0, [r1, r2]") }
// the base written right before (scaled offset, and an immediate offset)
K static u32 k_base_dep(u32 n, u32 p)    { LOOP("add r1, r1, #0\nldr r0, [r1, r2, lsl #2]") }
K static u32 k_base_indep(u32 n, u32 p)  { LOOP("add r3, r3, #0\nldr r0, [r1, r2, lsl #2]") }
K static u32 k_bimm_dep(u32 n, u32 p)    { LOOP("add r1, r1, #0\nldr r0, [r1, #0]") }
K static u32 k_bimm_indep(u32 n, u32 p)  { LOOP("add r3, r3, #0\nldr r0, [r1, #0]") }
// distance 2: one unrelated instruction between the write and the load
K static u32 k_lsl2_d2(u32 n, u32 p)     { LOOP("add r2, r2, #0\nmov r4, r4\nldr r0, [r1, r2, lsl #2]") }
K static u32 k_lsl2_d2i(u32 n, u32 p)    { LOOP("add r3, r3, #0\nmov r4, r4\nldr r0, [r1, r2, lsl #2]") }
// a store with a scaled offset (r0 = 0: the word stays 0)
K static u32 k_st_lsl2_dep(u32 n, u32 p)   { LOOP("mov r0, #0\nadd r2, r2, #0\nstr r0, [r1, r2, lsl #2]") }
K static u32 k_st_lsl2_indep(u32 n, u32 p) { LOOP("mov r0, #0\nadd r3, r3, #0\nstr r0, [r1, r2, lsl #2]") }
// the offset loaded (not computed) right before: the load-use interlock (R92) on an address operand
K static u32 k_ldoff_dep(u32 n, u32 p)   { LOOP("ldr r2, [r1, #4]\nldr r0, [r1, r2, lsl #2]") }
K static u32 k_ldoff_indep(u32 n, u32 p) { LOOP("ldr r3, [r1, #4]\nldr r0, [r1, r2, lsl #2]") }
// calibration: the two-instruction body with no load
K static u32 k_alu2(u32 n, u32 p)        { LOOP("add r3, r3, #0\nadd r4, r4, #0") }

typedef u32 (*Kern)(u32 n, u32 p);
static u32 s_dtcm[16] DTCM_BSS __attribute__((aligned(32)));

static u32 run(Kern k, u32 n, u32 p)
{
	u32 best = ~0u;
	for (int r = 0; r < 6; r++) {
		ArmIrqState st = armIrqLockByPsr();
		k(1, p);                // warms the kernel's I-cache lines
		u32 t0 = now32();
		k(n, p);
		u32 t = now32() - t0;
		armIrqUnlockByPsr(st);
		if (r && t < best) best = t;
	}
	return best;
}

typedef struct { const char* name; Kern k; int insns; } Row;

int main(void)
{
	hw_init(VERSION " - scaled register offsets");
	const Row rows[] = {
		{ "alu2_calibration", k_alu2, 2 },
		{ "ldr_lsl2_offset_dep", k_lsl2_dep, 2 },     { "ldr_lsl2_offset_indep", k_lsl2_indep, 2 },
		{ "ldr_lsr1_offset_dep", k_lsr1_dep, 2 },     { "ldr_lsr1_offset_indep", k_lsr1_indep, 2 },
		{ "ldr_reg_offset_dep", k_reg_dep, 2 },       { "ldr_reg_offset_indep", k_reg_indep, 2 },
		{ "ldr_lsl2_base_dep", k_base_dep, 2 },       { "ldr_lsl2_base_indep", k_base_indep, 2 },
		{ "ldr_imm_base_dep", k_bimm_dep, 2 },        { "ldr_imm_base_indep", k_bimm_indep, 2 },
		{ "ldr_lsl2_offset_dist2", k_lsl2_d2, 3 },    { "ldr_lsl2_offset_dist2_indep", k_lsl2_d2i, 3 },
		{ "str_lsl2_offset_dep", k_st_lsl2_dep, 3 },  { "str_lsl2_offset_indep", k_st_lsl2_indep, 3 },
		{ "ldr_lsl2_offset_loaded", k_ldoff_dep, 2 }, { "ldr_lsl2_offset_loaded_indep", k_ldoff_indep, 2 },
	};
	const int nrows = sizeof rows / sizeof rows[0];
	// tb_ds test channel (tools/ds-tests/README.md "Result block"): cyc_per_body_x100 in row order
	struct { vu32 magic, n, mask, done, value[32]; } *res = (void*)0x023F0000;
	res->magic = 0x52545344; res->n = nrows; res->done = 0; res->mask = (1u << nrows) - 1;
	s_dtcm[0] = 0; s_dtcm[1] = 0;   // the word every address reads, and the loaded offset (0)
	hw_csv_header("scaledoff.csv", "case,insns,n1,n2,t1,t2,cyc_per_body_x100\n");
	const u32 p = (u32)s_dtcm, n1 = 16, n2 = 64;
	for (int i = 0; i < nrows; i++) {
		const Row* r = &rows[i];
		iprintf("\x1b[4;0H%2d %-30s", i, r->name);
		if (!hw_step_begin("scaledoff_progress.txt", r->name)) continue;   // done, or started before a hang
		u32 t1 = run(r->k, n1, p), t2 = run(r->k, n2, p);
		u32 c = (u32)((u64)(t2 - t1) * 2 * 100 / ((n2 - n1) * 64));
		res->value[i] = c;
		char line[128];
		int len = snprintf(line, sizeof line, "%s,%d,%lu,%lu,%lu,%lu,%lu\n", r->name, r->insns, (unsigned long)n1,
		                   (unsigned long)n2, (unsigned long)t1, (unsigned long)t2, (unsigned long)c);
		hw_append("scaledoff.csv", line, len);
		hw_step_done("scaledoff_progress.txt", r->name);
	}
	res->done = 1;
	Buf info = {0};
	buf_printf(&info, "%s\nbuilt %s %s\ncycles are ARM9 cycles (67 MHz) per body (insns instructions); 64 bodies per"
	           " iteration, differential n1/n2, best of 5; kernels in main RAM, I-cache warm; every address is a DTCM"
	           " word; dep: the address operand written by the instruction right before, indep: an unrelated register\n",
	           VERSION, __DATE__, __TIME__);
	buf_write(&info, "scaledoff_info.txt");
	hw_done();
}
