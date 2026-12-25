#!/bin/bash
# dsunits_gen.sh GX_C OUT: the geometry lists of sw/hwref/dsunits (GX_C: its gx.c, compiled here as it is, so the lists are the DS
# test's own) as GX traces for tb_geom: OUT/NAME_a (n1 bodies) and NAME_b (n2), the same list in each of two frames; OUT/cases.txt:
# name n1 n2. dsunits_cmp.py then gives the engine's system cycles a body, the DS test's `last` (its time to the last polygon).
set -e; mkdir -p "$2"; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; cp "$1" "$T/gx.c"
cat > "$T/dsunits.h" <<'H'
#include <stdint.h>
#include <stdbool.h>
#include <stdio.h>
typedef uint8_t u8; typedef uint16_t u16; typedef uint32_t u32; typedef int32_t s32;
typedef struct { int x; } Buf;
static uint32_t reg_; static u32 gxp_timeouts;
#define REG32(a) reg_
#define REG16(a) reg_
#define R_GXSTAT reg_
#define R_DISPCNT reg_
#define R_DISP3DCNT reg_
#define GXSTAT_BUSY 0
#define GXSTAT_LEVEL(s) 0
#define FRAME_CYC 560190u
#define REPS_OR(n) n
#define iprintf(...) (void)0
#define buf_printf(...) (void)0
#define DC_FlushRange(a, b) (void)0
static u32 gxp_ramcount(void) { return 0; } static u32 now32(void) { return 0; } static bool step(const char* n) { return n; }
static void gxp_reset_geometry(void) {} static bool gxp_put(u8 c, u32 p) { return c + p; } static bool gxp_wait_idle(void) { return 1; }
static bool gxp_swap(u32 a) { return !a; } static void step_end(const char* a, const char* b, Buf* c) {} static void hw_csv_header(const char* a, const char* b) {}
static void glInit(void) {} static inline long slope_x100(u32 a, u32 b, u32 c, u32 d) { return 0; }
H
cat > "$T/main.c" <<'M'
#include "gx.c"
static FILE* f;
static void le(u32 v) { fwrite(&v, 4, 1, f); }
static void z(int n) { while (n--) fputc(0, f); }
static void C(u8 c, u32 p) { fputc('C', f); fputc(c, f); le(p); }
static void trace(const char* dir, const Case* k, char s, int n) {
    char p[512]; snprintf(p, sizeof p, "%s/%s_%c.gx.bin", dir, k->name, s); f = fopen(p, "wb");
    fputs("NDSGX001V", f); z(4 + 9 + 4 * 0x20000 + 0x10000 + 2 * 0x4000 + 0x8000 + 0x4000);
    build(k, n); if (s_over) { fprintf(stderr, "%s too long\n", k->name); exit(1); }
    for (int fr = 0; fr < 3; fr++) {
        C(0x10, 0); C(0x15, 0); C(0x10, 3); C(0x15, 0); C(0x10, 2); C(0x15, 0); C(0x60, 255u << 16 | 191u << 24);
        int q = 0; for (int i = 0; i < s_nc; i++) { if (!s_np[i]) C(s_c[i], 0); for (int j = 0; j < s_np[i]; j++) C(s_c[i], s_p[q++]); }
        C(0x50, 0); fputc('F', f); le(2 * fr + 1); z(16 + 1 + 64 + 16 + 8 + 32); le(0x3F000000 | 31 << 16); le(0x7FFF);
    }
    fclose(f);
}
int main(int c, char** v) {
    char p[512]; snprintf(p, sizeof p, "%s/cases.txt", v[1]); FILE* t = fopen(p, "w");
    for (unsigned i = 0; i < sizeof s_cases / sizeof *s_cases + 1; i++) {
        const Case* k = i < sizeof s_cases / sizeof *s_cases ? &s_cases[i] : &s_risky[0];
        trace(v[1], k, 'a', k->n1); trace(v[1], k, 'b', k->n2); fprintf(t, "%s %d %d\n", k->name, k->n1, k->n2);
    }
    fclose(t); return 0;
}
M
sed -i '1i #include <stdlib.h>' "$T/main.c"
gcc -w -O1 -I"$T" -o "$T/gen" "$T/main.c"; "$T/gen" "$2"; wc -l < "$2/cases.txt"
