#!/bin/bash
# gxmix_gen.sh OUTDIR: the hardware probe gxburst's micro-mixes (sw/hwref/gxburst/main.c gen_mix, taken from there as they
# are) as census GX traces for tb_geom, and mix_ds.txt: name, the DS's cycles to idle (33.5 MHz; runs 30 and 33), polygons,
# vertices. Two frames a trace, each the mix's setup, its body, a swap; mix_setup is the setup alone.
#   sim/gpu3d/gxmix_gen.sh OUT; tb_geom --trace OUT/mix_a_tri.gx.bin --frames 2; sim/gpu3d/gxmix_cmp.py OUT SUM
set -e
R=$(cd "$(dirname "$0")/../.." && pwd); O=$1; mkdir -p "$O"; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
{ cat <<'C'
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <stdbool.h>
#include <stdlib.h>
typedef uint8_t u8; typedef uint16_t u16; typedef uint32_t u32; typedef int32_t s32;
typedef struct { u8 cmd, np; u16 pad; u32 p, off; } Cmd;
static Cmd s_cmd[65536]; static u32 s_par[262144]; static u32 s_ncmd, s_np;
C
  sed -n '/^\/\/ ---- v5: geometry session.s micro-mixes/,/^static void run_mix/p' "$R/sw/hwref/gxburst/main.c" | sed '$d'
  cat <<'C'
static FILE* f;
static void c(u8 k, u32 v) { fputc('C', f); fputc(k, f); fwrite(&v, 4, 1, f); }
static void z(int n) { while (n--) fputc(0, f); }
static void w(u32 v) { fwrite(&v, 4, 1, f); }
static void one(const char* dir, const char* name, int id)
{
	char p[512]; snprintf(p, sizeof p, "%s/mix_%s.gx.bin", dir, name); f = fopen(p, "wb");
	fwrite("NDSGX001", 8, 1, f); fputc('V', f); w(0); z(9);
	z(0x20000 * 4 + 0x10000 + 0x4000 + 0x4000 + 0x8000 + 0x4000);
	for (int fr = 0; fr < 2; fr++) {
		gen_mix(id < 0 ? 0 : id);
		for (int i = 0; i < s_nsetup; i++) c(s_setup[i][0], s_setup[i][1]);
		if (id >= 0) for (u32 i = 0; i < s_ncmd; i++) {
			if (!s_cmd[i].np) c(s_cmd[i].cmd, 0);
			for (int q = 0; q < s_cmd[i].np; q++) c(s_cmd[i].cmd, s_par[s_cmd[i].p + q]);
		}
		c(0x50, 0);
		fputc('F', f); w(2 * fr + 1); w(0); w(0); w(0); w(0); fputc(0, f); z(64 + 16); w(0); w(0); z(32);
		w(0x3F000000 | (31 << 16)); w(0x7FFF);
	}
	fclose(f);
}
int main(int argc, char** argv)
{
	one(argv[1], "setup", -1);
	for (int i = 0; i < NMIX; i++) one(argv[1], s_mix_name[i], i);
	return 0;
}
C
} > "$T/g.c"
cc -O1 -w -o "$T/g" "$T/g.c" && "$T/g" "$O"
H=$R/tools/hwref/results
{ tar --zstd -xOf "$H/ds-20261025-run30-onetrip.tar.zst" ./gxmix.csv 2>/dev/null || tar --zstd -xOf "$H/ds-20261025-run30-onetrip.tar.zst" gxmix.csv
  git -C "$R" show HEAD:docs/results/pocket-timing-20261127/ds/gxmix.csv | sed 1d; } | awk -F, '$2==0 {print $1, $9, $6, $7}' | awk '!s[$1]++' > "$O/mix_ds.txt"
wc -l < "$O/mix_ds.txt"
