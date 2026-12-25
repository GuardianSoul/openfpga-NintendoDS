#!/usr/bin/env python3
"""The save-state program's 3D replay (sw/savestate/ss9.c gx_replay, the real text of FILE or git REF) on melonDS's rules for the
matrix and light commands (references/melonDS GPU3D.cpp: 15h, 16h, 1Ah, 32h, 50h): after a load, the four light directions, their
specular reciprocals, the four current matrices and the last SWAP_BUFFERS parameter must be the saved ones, whatever the running game left in the engine.

    sim/pocket_ds/ss_light_test.py [REF:]      (default: this tree's file)"""
import re, subprocess, sys, tempfile
from pathlib import Path
ROOT = Path(__file__).resolve().parents[2]; F = 'sw/savestate/ss9.c'
src = subprocess.check_output(['git', 'show', sys.argv[1].rstrip(':') + ':' + F], cwd=ROOT, text=True) if len(sys.argv) > 1 else (ROOT / F).read_text()
def fn(name):
    i = re.search(r'^(?:__attribute__\(\([^\n]*\)\) )?static [^\n;]*\b' + name + r'\([^;{]*\)[^\n;{]*\n?\{', src, re.M).start()
    j = src.index('{', i); n = 0
    for k in range(j, len(src)):
        n += (src[k] == '{') - (src[k] == '}')
        if not n: return src[i:k + 1] + '\n'
C = r'''
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
typedef uint32_t u32; typedef int32_t s32; typedef int16_t s16; typedef int64_t s64;
#define IO 0
static s32 M[4][16]; static u32 md, pw[16], np, sp, prsp, sw; static s32 L[4][3], rec[4];      // M: projection, position, vector, texture
static void ident(s32* m) { for (int i = 0; i < 16; i++) m[i] = i % 5 ? 0 : 4096; }
static void mul3(s32* m, const s32* s) { s32 t[12]; memcpy(t, m, 48);
    for (int r = 0; r < 3; r++) for (int c = 0; c < 4; c++) m[4*r+c] = ((s64)s[3*r]*t[c] + (s64)s[3*r+1]*t[4+c] + (s64)s[3*r+2]*t[8+c]) >> 12; }
static void light(u32 p) { u32 l = p >> 30; s32* V = M[2]; s32 d[3] = {(s32)(p << 22) >> 22, (s32)(p << 12) >> 22, (s32)(p << 2) >> 22};
    s32 q[3]; for (int k = 0; k < 3; k++) { q[k] = (s32)((u32)d[0]*V[k] + (u32)d[1]*V[4+k] + (u32)d[2]*V[8+k]); L[l][k] = (s32)((u32)-(q[k] >> 12) << 21) >> 21; }
    s32 den = -((s32)((u32)q[2] << 9) >> 21) + 512; rec[l] = den ? (1 << 18) / den : 0; }
static void g(u32 a, u32 v) {
    switch (a) {
    case 0x440: md = v & 3; break;
    case 0x454: ident(M[md]); if (md == 2) ident(M[1]); break;
    case 0x458: pw[np++] = v; if (np == 16) { np = 0; memcpy(M[md], pw, 64); if (md == 2) memcpy(M[1], pw, 64); } break;
    case 0x468: pw[np++] = v; if (np == 9) { np = 0; mul3(M[md], (s32*)pw); if (md == 2) mul3(M[1], (s32*)pw); } break;
    case 0x540: sw = v & 3; break;
    case 0x4C8: light(v); break; } }
static u32 R32(u32 a) { return sp << 8 | prsp << 13; }
static void gx_wait(void) {}
static void frame_end(void) {}
static u32 raw5(const u32* p, u32 m, u32 v) { return v; }
static u32 c5(const u32* p, u32 sh) { return 0; }
static u32 gxw_viewport(const u32* p) { return 0; }
'''
C += ''.join(fn(n) for n in ('mtx', 'mode', 'gx_replay')).replace('__attribute__((noinline, minsize)) ', '')
C += r'''
static s32 rnd(s32 a) { return rand() % (2 * a + 1) - a; }
static void any(s32* m, s32 a) { for (int i = 0; i < 16; i++) m[i] = rnd(a); }
int main(void) { int bad = 0, n = 20000, lbad = 0;
    for (int t = 0; t < n; t++) { static u32 rf[0x800]; s32 L0[4][3], r0[4], M0[4][16];
        for (int i = 0; i < 0x800; i++) rf[i] = rnd(4096);
        for (int l = 0; l < 4; l++) { any(M[2], t & 1 ? 4096 : 2364); light((rand() & 0x3FFF) << 16 | (rand() & 0xFFFF) | (u32)l << 30); }   // the game's lights, each through its own matrix
        for (int i = 0; i < 4; i++) any(M[i], 1 << 20);
        memcpy(L0, L, sizeof L); memcpy(r0, rec, sizeof rec); memcpy(M0, M, sizeof M);
        for (int l = 0; l < 4; l++) for (int k = 0; k < 3; k++) rf[0x100 + 16*l + k] = L[l][k];
        for (int i = 0; i < 16; i++) { rf[0x030 + i] = M[3][i]; rf[i] = M[0][i]; rf[0x010 + i] = M[1][i]; rf[0x020 + i] = M[2][i]; }
        rf[0x0D7] = rand(); sp = rf[0x0D7] & 31; prsp = 0;
        for (int i = 0; i < 4; i++) any(M[i], 8192);                                     // what the running game left
        memset(L, 0, sizeof L); memset(rec, 0, sizeof rec); np = 0; md = rand() & 3; sw = 0;           // (gx_clear's swaps: 0)
        gx_replay(rf, 0);
        for (int l = 0; l < 4; l++) { int ld = memcmp(L[l], L0[l], 12) != 0; lbad += ld; if (rec[l] != r0[l]) bad++;
            if (!t) printf("light %d: %5d %5d %5d  saved %5d %5d %5d%s\n", l, L[l][0], L[l][1], L[l][2], L0[l][0], L0[l][1], L0[l][2], ld ? "  WRONG" : ""); }
        if (memcmp(M, M0, sizeof M)) bad++;
        if (sw != (rf[0x0DD] & 3)) bad++; }
    printf("%d of %d light directions wrong, %d other differences (reciprocals, matrices, the last SWAP_BUFFERS parameter)\n%s\n", lbad, 4 * n, bad, lbad || bad ? "FAIL" : "PASS");
    return lbad || bad; }
'''
with tempfile.TemporaryDirectory() as d:
    (Path(d) / 't.c').write_text(C)
    subprocess.run(['clang', '-O1', '-w', '-fwrapv', '-o', d + '/t', d + '/t.c'], check=True)
    sys.exit(subprocess.run([d + '/t']).returncode)
