#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""The boot program's choice of the save chip (sw/boot/boot9.s, docs/saves.md), run from the boot ROM's own bytes for every
code of the list and some that are not in it, with every .sav size type (0xF1C). A small ARM interpreter in C runs the part
from `ldr r4, [r9, #0x1C]` to `orr r3, r3, r2, lsl #4`.

    python3 sim/ds/savelist_boot_test.py [--mutate]

Rules: the ROM tables' type wins; then the list's type; a listed EEPROM 8 KiB game keeps it whatever the .sav's size, but
64 KiB (the same commands) is taken unless the list names the whole code; so does an unlisted code whose first letter has a row; another unlisted code takes the
.sav's type, else EEPROM 8 KiB. --mutate: faults planted in the assembler text must be caught.
"""
from pathlib import Path
import re, struct, subprocess, sys, tempfile
ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'tools/ds'))
import savelist

C = r'''
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
typedef uint32_t u32;
static unsigned char m[8192]; static u32 r[16], io; static int N, Z, CF, V; static long steps, most;
static void die(const char *s, u32 pc, u32 x) { printf("interpreter: %s at %x: %08x\n", s, pc, x); exit(2); }
static u32 rd(u32 a, int b, u32 pc) { if (a == 0x0400001C && !b) return io; if (a >= 8192 || (!b && a & 3)) die("address", pc, a);
    u32 v; if (b) return m[a]; memcpy(&v, m + a, 4); return v; }
static u32 sh(u32 v, int t, u32 n, int *c) { if (!n) return v; if (n > 31) die("shift", 0, n);
    if (t == 0) { *c = v >> (32 - n) & 1; return v << n; } if (t == 1) { *c = v >> (n - 1) & 1; return v >> n; }
    if (t == 3) { *c = v >> (n - 1) & 1; return v >> n | v << (32 - n); } die("asr", 0, n); return 0; }
static int cond(u32 c) { switch (c) { case 0: return Z; case 1: return !Z; case 2: return CF; case 3: return !CF; case 4: return N; case 5: return !N;
    case 14: return 1; } die("condition", 0, c); return 0; }
static u32 run(u32 pc, u32 end, u32 code, u32 info) {
    memset(r, 0, sizeof r); r[7] = code; r[9] = 0x04000000; io = info; r[2] = 2; long n = 0;
    for (; pc != end; n++) {
        if (n > 3000000 || pc >= 8192) die("runs away", pc, code);
        u32 x = rd(pc, 0, pc), at = pc; r[15] = pc + 8; pc += 4;
        if (!cond(x >> 28)) continue;
        if ((x >> 25 & 7) == 5) { if (x >> 24 & 1) die("bl", at, x); pc = r[15] + ((int32_t)(x << 8) >> 6); continue; }
        if ((x >> 26 & 3) == 1) { u32 o = x & 0xFFF; int c; if (!(x >> 20 & 1) || x >> 21 & 1) die("store", at, x);
            if (x >> 25 & 1) o = sh(r[x & 15], x >> 5 & 3, x >> 7 & 31, &c);
            u32 b = r[x >> 16 & 15], a = x >> 23 & 1 ? b + o : b - o;
            u32 v = rd(x >> 24 & 1 ? a : b, x >> 22 & 1, at); if (!(x >> 24 & 1)) r[x >> 16 & 15] = a; r[x >> 12 & 15] = v; continue; }
        if (x >> 26 & 3) die("instruction", at, x);
        if ((x & 0x0FC000F0) == 0x90) { if (x >> 20 & 1) die("muls", at, x); u32 v = r[x & 15] * r[x >> 8 & 15]; if (x >> 21 & 1) v += r[x >> 12 & 15]; r[x >> 16 & 15] = v; continue; }
        int c = CF; u32 b, a = r[x >> 16 & 15], v = 0; int wr = 1, op = x >> 21 & 15, ar = 0;
        if (x >> 25 & 1) { u32 k = x >> 7 & 30; b = k ? (x & 255) >> k | (x & 255) << (32 - k) : x & 255; }
        else if (x >> 4 & 1) { if (x >> 7 & 1) die("instruction", at, x); b = sh(r[x & 15], x >> 5 & 3, r[x >> 8 & 15] & 255, &c); }
        else { u32 k = x >> 7 & 31; if (!k && x >> 5 & 3) die("shift by 32", at, x); b = sh(r[x & 15], x >> 5 & 3, k, &c); }
        switch (op) { case 0: v = a & b; break; case 1: v = a ^ b; break; case 2: v = a - b; ar = 1; break; case 4: v = a + b; ar = 2; break;
            case 8: v = a & b; wr = 0; break; case 10: v = a - b; wr = 0; ar = 1; break; case 12: v = a | b; break; case 13: v = b; break;
            case 14: v = a & ~b; break; default: die("operation", at, x); }
        if (x >> 20 & 1) { N = v >> 31; Z = !v; CF = ar == 1 ? a >= b : ar == 2 ? v < a : c; }
        if (wr) { if ((x >> 12 & 15) == 15) die("writes the pc", at, x); r[x >> 12 & 15] = v; }
    }
    if (n > most) most = n;
    return r[2]; }
int main(int c, char **v) { FILE *f = fopen(v[1], "rb"); if (!fread(m, 1, 8192, f)) return 2; u32 s = strtoul(v[2], 0, 16), e = strtoul(v[3], 0, 16), a, b;
    while (scanf("%x %x", &a, &b) == 2) printf("%u\n", run(s, e, a, b)); fprintf(stderr, "%ld", most); }
'''


def want(ent, e8, letters, code, info, whole):
    if info & 0x80:
        return info >> 4 & 7
    t = ent.get(code)
    if code in whole:
        return t
    if t is not None and (t != 2 or code in e8):
        return 3 if t == 2 and info & 15 == 11 else t
    if code[0] in letters and savelist.ci(code[1]) is not None and savelist.ci(code[2]) is not None:
        return 3 if info & 15 == 11 else 2
    return info & 7 if info & 8 else 2


def build(d, subs=()):
    """the boot ROM's bytes and the part's addresses, from the sources (subs: planted faults in boot9.s)"""
    subprocess.run(['make', '-s', 'bootrom', f'BOOT_B={d}'], cwd=ROOT, check=True, capture_output=True)
    if subs:
        s = (ROOT / 'sw/boot/boot9.s').read_text()
        for a, b in subs:
            assert s.count(a) == 1, (a, s.count(a))
            s = s.replace(a, b)
        t = ROOT / 'sw/boot/.boot9_mut.s'
        t.write_text(s)
        try:
            log = subprocess.run(['make', '-n', '-B', f'{d}/boot9.o', f'BOOT_B={d}'], cwd=ROOT, check=True, capture_output=True, text=True).stdout
            cmd = next(l for l in log.splitlines() if 'sw/boot/boot9.s' in l).replace('sw/boot/boot9.s', 'sw/boot/.boot9_mut.s')
            subprocess.run(cmd, shell=True, cwd=ROOT, check=True)
        finally:
            t.unlink()
        subprocess.run(['make', '-s', 'bootrom', f'BOOT_B={d}'], cwd=ROOT, check=True, capture_output=True)
    b = (Path(d) / 'bootrom.bin').read_bytes()
    w = struct.unpack(f'<{len(b) // 4}I', b[:len(b) & ~3])
    s, e = [i * 4 for i, x in enumerate(w) if x == 0xE599401C], [i * 4 for i, x in enumerate(w) if x == 0xE1833202]
    assert len(s) == 1 and len(e) == 1 and s[0] < e[0], (s, e)
    return Path(d) / 'bootrom.bin', s[0], e[0]


def check(d, exe, subs=(), full=True):
    rom, s, e = build(d, subs)
    ent, blob = savelist.build()
    whole = {(int.from_bytes(blob[i:i + 4], 'little') & 0x7F7F7F7F).to_bytes(4, 'little').decode() for i in range(32, 32 + 4 * blob[0] + 1024 * blob[1], 4)}
    e8, letters = savelist.listed8k(), blob[16:32].rstrip(b'\0').decode()
    pre = {c[:3] for c in ent}                       # (another version of a listed game takes its type: not among these)
    codes = sorted(ent) + [c for c in ('XXXX', 'ZZZE', '####', 'A##E', 'AZZE', 'A0ZE', 'AQ0E', 'YZ9P', 'TZZE', 'aBCE', 'A:0E', 'I[AE') if c[:3] not in pre]
    if not full:
        codes = codes[::7] + ['A2DE', 'XXXX', 'CPUE']
    infos = [0, 0x80 | 6 << 4, 0x80, 0xAA] + [8 | t for t in range(8)] if full else [0, 10, 11, 14, 0xE0]
    q = [(c, i) for c in codes for i in infos]
    r = subprocess.run([exe, rom, f'{s:x}', f'{e:x}'], input=''.join(f'{int.from_bytes(c.encode("latin1"), "little"):x} {i:x}\n' for c, i in q),
                       capture_output=True, text=True)
    if r.returncode:
        return len(q), [r.stdout.strip()[-100:]], 0
    bad = [f'{c} info {i:02x}: {g}, want {want(ent, e8, letters, c, i, whole)}' for (c, i), g in zip(q, map(int, r.stdout.split()), strict=True)
           if g != want(ent, e8, letters, c, i, whole)]
    return len(q), bad, int(r.stderr)


MUT = [('        beq     20f\n', '        beq     19f\n'), ('        cmp     r0, #0x0B ', '        cmp     r0, #0x0E '), ('        moveq   r2, #3\n', ''),
       ('        andne   r2, r4, #7\n', ''), ('        moveq   r2, #3\n        b       6f\n', '        moveq   r2, #3\n')]
with tempfile.TemporaryDirectory() as d:
    (Path(d) / 't.c').write_text(C)
    subprocess.run(['clang', '-O2', '-w', '-fwrapv', '-o', d + '/t', d + '/t.c'], check=True)
    n, bad, most = check(d + '/clean', d + '/t')
    print(f'{n} lookups, {len(bad)} wrong, at most {most} instructions; boot ROM {(Path(d) / "clean/bootrom.bin").stat().st_size} of 8192 bytes')
    for b in bad[:8]:
        print('  ' + b)
    miss = 0
    for i, m in enumerate(MUT if '--mutate' in sys.argv else []):
        _, b, _ = check(f'{d}/m{i}', d + '/t', [m], False)
        miss += not b
        print(f'fault {i} [{m[0].strip()} -> {m[1].strip() or "removed"}]: ' + (f'caught, {len(b)} wrong ({b[0]})' if b else 'MISSED'))
sys.exit('FAIL' if bad or miss else print('PASS'))
