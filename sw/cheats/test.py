#!/usr/bin/env python3
"""The built cheat programs (nds_cheat.bin) on emu.c's ARM interpreter against a plain model written from GBATEK's code list and the
Cheat Manager's docs/cheat-file.md, and planted bugs that must be caught: sw/cheats/test.py [--n RUNS] [--seed S] [--mutate] [--jobs J]
--count LIST: a code list's instructions in one frame"""
import argparse, contextlib, ctypes, io, multiprocessing, random, struct, subprocess, sys, tempfile
from pathlib import Path
HERE = Path(__file__).resolve().parent
M = 0xFFFFFFFF
LIST, HDR, MSG, WIN, WSZ = 0x18800, 0x027FFE00, 0x027FF880, 0x02001000, 0x180
FILE9, NAME9, PROG9, SRAM9, LIST9, CTL = 0x06844000, 0x0684A000, 0x06840000, 0x03828000, 0x03828800, 0x04000F1C
ID = 0x454D4441     # ADME

MIX = bytes(i if i % 5 == 4 else (0, 1, 0x80, 0xFF)[i % 5] for i in range(256))      # (half of a window's bytes and more: 0, 1, 80, FF)

SRC = ('cheat.h', 'run7.s', 'entry7.s', 'read9.c', 'entry9.s', 'cheat.ld', 'build.sh')
MUT = {  # name: (file, old, new)
 'write16-adds-no-offset': ('run7.s', 'add     r3, r0, r10\n        sub     r3, r3, #0x10000000', 'mov     r3, r0\n        sub     r3, r3, #0x10000000'),
 'if-greater-signed': ('run7.s', 'movls   r12, #1', 'movle   r12, #1'),
 'if-less-or-equal': ('run7.s', 'movhs   r12, #1', 'movhi   r12, #1'),
 'if-half-mask-not-inverted': ('run7.s', 'bic     r3, r3, r1, lsr #16', 'and     r3, r3, r1, lsr #16'),
 'if-zero-address': ('run7.s', 'moveq   r3, r10\n        bic     r3, r3, #3\n        ldr ', 'bic     r3, r3, #3\n        ldr '),
 'if-in-false-not-nested': ('run7.s', 'false:  mov     r12, r12, lsl #1', 'false:'),
 'endif-ends-all': ('run7.s', 'mov     r12, r12, lsr #1 ', 'mov     r12, #0 '),
 'loop-once-less': ('run7.s', 'bhs     loop\n        mov     r5, #0', 'bhi     loop\n        mov     r5, #0'),
 'next-keeps-conditions': ('run7.s', '        mov     r12, r6\n', ''),
 'd2-keeps-offset': ('run7.s', '#0x02000000\n        moveq   r10, #0\n', '#0x02000000\n'),
 'counter-stops-in-false': ('run7.s', '        str     r3, [r7, #12]\n        cmp     r12, #0\n', '        cmp     r12, #0\n        streq   r3, [r7, #12]\n'),
 'e-data-run-as-codes': ('run7.s', 'add     r2, r1, #7', 'add     r2, r1, #0'),
 'e-past-the-end': ('run7.s', '        movhi   r1, r3\n', ''),
 'store-half-steps-4': ('run7.s', 'add     r10, r10, #2', 'add     r10, r10, #4'),
 'f-adds-offset': ('run7.s', '        mov     r3, r10\n        b       copy', '        mov     r3, r10\n        add     r2, r2, r10\n        b       copy'),
 'copy-drops-the-rest': ('run7.s', '        beq     loop\n        add     r1, r1, #4\n', '        b       loop\n'),
 'runs-in-the-menu': ('run7.s', '        cmp     r1, #7\n', '        cmp     r1, r1\n'),
 'runs-in-the-menu-2': ('run7.s', 'cmpeq   r1, #6', 'cmpeq   r1, r1'),
 'stray-write':            ('run7.s', 'movlo   r3, #0', 'movlo   r3, r3'),
 'stray-write-high':       ('run7.s', 'movhs   r3, #0', 'movhs   r3, r3'),
 'stray-byte':             ('run7.s', 'sub     r3, r3, #0x20000000\n        movs    r2, r3, lsr #24\n        bleq    low\n', 'sub     r3, r3, #0x20000000\n'),
 'stray-copy':             ('run7.s', '        bne     3f\n        cmp     r2, r9', '        b       3f\n        cmp     r2, r9'),
 'stray-copy-past-the-list': ('run7.s', '        cmp     r1, r0\n        bhi     loop\n3:', '3:'),
 'other-program': ('run7.s', 'cmpeq   r1, r0\n', 'cmpeq   r1, r1\n'),
 'a-frame-early': ('run7.s', 'cmp     r2, #8 ', 'cmp     r2, #7 '),
 'entry-loses-a-register': ('entry7.s', 'pop     {r0-r7, lr}', 'pop     {r0-r6, r8, lr}'),
 'menu-never-waits':       ('read9.c', '& 2 ? 0 : RUNS', '& 2 ? RUNS : RUNS'),
 'c1-c2-run':              ('read9.c', 'if (a >> 24 == 0xC1 || a >> 24 == 0xC2)', 'if (0)'),
 'c2-run':                 ('read9.c', ' || a >> 24 == 0xC2)', ')'),
 'e-data-taken-for-c1':    ('read9.c', 'if (a >> 28 == 14) i +=', 'if (0) i +='),
 'revision-0-unread':      ('read9.c', 'rev >= 10', 'rev - 1 >= 9'),
 'restart-keeps-the-program': ('read9.c', '        program();\n        if (l->id', '        if (l->id'),
 'old-codes-kept':         ('read9.c', 'l->id = l->n = l->started = 0;', 'l->id = 0;'),
 'no-sum':                 ('read9.c', 'if (!sum)', 'if (1)'),
 'name-check-ignored':     ('read9.c', '!(F(e + 8) | F(e + 12))', '!F(e + 8)'),
 'own-game-left-out':      ('read9.c', 'u32 pass = name ? 0 : 1', 'u32 pass = 1'),
 'own-game-last':          ('read9.c', 'if (pass ? F(e) == id', 'if (pass != 2 ? pass == 0 ? 0 : F(e) == id'),
 'own-game-off-uses-all':  ('read9.c', ': F(e + 12) == name)', ': F(e + 12) == name && F(e + 20))'),
 'empty-game-taken':       ('read9.c', '!(F(e + 8) | F(e + 12)) && F(e + 20)', '!(F(e + 8) | F(e + 12))'),
 'no-name-fits-all':       ('read9.c', 'u32 pass = name ? 0 : 1', 'u32 pass = 0'),
 'name-with-folder':       ('read9.c', "if (c == '/') { s = dot = 0; continue; }", ''),
 'name-first-dot':         ('read9.c', "if (c == '.') {", "if (c == '.' && !dot) {"),
 'name-dot-of-folder':     ('read9.c', "s = dot = 0; continue;", "s = 0; continue;"),
 'name-with-extension':    ('read9.c', 'return dot ? cut : s', 'return s'),
 'name-letters-signed':    ('read9.c', 's = s * 33 + c;', 's = s * 33 + (u32)(int)(signed char)c;'),
 'name-255-bytes':         ('read9.c', 'i < 256', 'i < 255'),
 'revision-ignored':       ('read9.c', 'if (pass == 1 && rev >= 10) continue;', 'if (pass == 1) continue;'),
 'plain-before-revision':  ('read9.c', 'u32 want = pass == 2 ?', 'u32 want = pass == 1 ?'),
 'header-kept':            ('read9.c', '    R32(FILE9) = 0;                     //', '    //'),
 'length-unchecked':       ('read9.c', ' && n <= (len - o) / 8', ''),
 'count-unchecked':        ('read9.c', ' && n <= CODES_MAX', ''),
 'restart-reads-again':    ('read9.c', 'if (R32(CTL) & CH_ON) ', 'if (0) '),
 'tag-unchecked':          ('read9.c', ' && F(4) == 0x0053444E', ''),
}

HOSTMEM = '''#define _GNU_SOURCE
#include <sys/mman.h>
#include <stdlib.h>
unsigned char* mem;
unsigned char* open_mem(void) {
    unsigned long g = 1ul << 32; char* p = mmap(0, 2 * g, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
    if (p == MAP_FAILED) abort();
    return mem = (unsigned char*)(((unsigned long)p + g - 1) & ~(g - 1)); }'''

def build(d, mut=None):
    """nds_cheat.bin (a planted bug: built here from the changed source) in a memory of 4 GiB, with the interpreter"""
    prog = HERE / 'nds_cheat.bin'
    if mut:
        for f in SRC:
            s = (HERE / f).read_text()
            if MUT[mut][0] == f:
                assert s.count(MUT[mut][1]) == 1, (mut, s.count(MUT[mut][1]))
                s = s.replace(MUT[mut][1], MUT[mut][2])
            (d / f).write_text(s)
        prog = d / 'mut.bin'; subprocess.run(['bash', d / 'build.sh', d / 'o', prog], check=True, stdout=subprocess.DEVNULL)
    (d / 'h.c').write_text(HOSTMEM)
    subprocess.run(['clang', '-w', '-O2', '-fwrapv', '-fno-strict-aliasing', '-shared', '-fPIC', '-o', d / 't.so', d / 'h.c', HERE / 'emu.c'], check=True)
    l = ctypes.CDLL(str(d / 't.so')); l.open_mem.restype = ctypes.c_void_p; l.base = l.open_mem()
    p = prog.read_bytes(); l.prog = p[:0x800]; ctypes.memmove(l.base + 0x18000, p, 0x800); ctypes.memmove(l.base + PROG9, p, len(p))
    return l

class Mem:                              # the model's memory: bytes, all others as the DS's side starts (0)
    def __init__(s): s.b = {}
    prog = b''
    def one(s, a):                      # a byte as the ARM7 reads it (0x00xxxxxx as emu.c's at7: this program and the list in it)
        a &= M
        if not a >> 24:
            a &= 0x1FFFF
            if a >= 0x18000: a &= ~0x4000
            if 0x1BE00 <= a < 0x1C000: raise TooLong        # (its stack: no value of the model's)
            if a >= 0x18000 and a - 0x18000 < len(s.prog): return s.prog[a - 0x18000]
        return s.b.get(a, 0)
    def r(s, a, n): return sum(s.one(a + i) << 8 * i for i in range(n))
    def w(s, a, n, v):
        for i in range(n): s.b[(a + i) & M] = v >> 8 * i & 255
    codes = (0, 0)
    def st(s, a, n, v):                 # a code's store: 0x00xxxxxx is the ARM7's BIOS, but for the list itself (C4)
        a &= M
        if a >> 24 or s.codes[0] <= a < s.codes[1]: s.w(a, n, v)
    def put(s, a, d):
        for i, c in enumerate(d): s.b[a + i] = c

def runs(b):
    """The model's bytes as (address, bytes) of neighbors: the PC's memory is set and compared by these"""
    out = []; start = last = None; cur = bytearray()
    for a in sorted(b):
        if a - 1 != last:
            if cur: out.append((start, bytes(cur)))
            start, cur = a, bytearray()
        cur.append(b[a]); last = a
    if cur: out.append((start, bytes(cur)))
    return out

class TooLong(Exception): pass

def model(m):                           # one frame, from GBATEK
    ident, n, started, _ = (m.r(LIST + 4 * i, 4) for i in range(4))
    if started < 8:                     # the DS's menu first: 8 frames after the firmware's messages say it starts this card
        if m.r(HDR + 12, 4) == ident and (m.r(MSG, 4), m.r(MSG + 4, 4)) == (7, 6): m.w(LIST + 8, 4, started + 1)
        return
    m.codes = LIST + 16, LIST + 16 + 8 * n
    code = lambda i: (m.r(LIST + 16 + 8 * i, 4), m.r(LIST + 20 + 8 * i, 4))
    pc, offset, data, conds, loop, steps = 0, 0, 0, [], None, 0
    add = lambda *v: sum(v) & M
    while pc < n:
        steps += 1
        if steps > 1500: raise TooLong
        here = pc; a, y = code(pc); pc += 1
        kind, x, sub = a >> 28, a & 0xFFFFFFF, a >> 24
        true = all(conds)
        if sub == 0xD0:
            if conds: conds.pop()
        elif sub in (0xD1, 0xD2):
            again = False
            if loop:
                start, left, saved = loop; conds = list(saved)
                if left: loop = (start, left - 1, saved); pc = start; again = True
                else: loop = None
            if sub == 0xD2 and not again: offset = data = 0; conds = []
        elif 3 <= kind <= 6:
            v = m.r((x or offset) & ~3, 4)
            conds.append(true and {3: y > v, 4: y < v, 5: y == v, 6: y != v}[kind])
        elif 7 <= kind <= 10:
            v = m.r((x or offset) & ~1, 2) & ~(y >> 16) & 0xFFFF; h = y & 0xFFFF
            conds.append(true and {7: h > v, 8: h < v, 9: h == v, 10: h != v}[kind])
        elif sub == 0xC5:
            c = add(m.r(LIST + 12, 4), 1); m.w(LIST + 12, 4, c)
            conds.append(true and (c & y & 0xFFFF) == y >> 16)
        elif kind == 14:
            size = min(y, 8 * (n - pc)); pc += (size + 7) // 8
            if true: copy(m, add(x, offset), LIST + 16 + 8 * (here + 1), size)
        elif not true: pass
        elif kind == 0: m.st(add(x, offset) & ~3, 4, y)
        elif kind == 1: m.st(add(x, offset) & ~1, 2, y)
        elif kind == 2: m.st(add(x, offset), 1, y)
        elif kind == 11: offset = m.r(add(x, offset) & ~3, 4)
        elif sub == 0xC0: loop = (pc, y, list(conds))
        elif sub == 0xC4: offset = LIST + 16 + 8 * here
        elif sub == 0xC6: m.st(y & ~3, 4, offset)
        elif sub == 0xD3: offset = y
        elif sub == 0xD4: data = add(data, y)
        elif sub == 0xD5: data = y
        elif sub == 0xD6: m.st(add(y, offset) & ~3, 4, data); offset = add(offset, 4)
        elif sub == 0xD7: m.st(add(y, offset) & ~1, 2, data); offset = add(offset, 2)
        elif sub == 0xD8: m.st(add(y, offset), 1, data); offset = add(offset, 1)
        elif sub == 0xD9: data = m.r(add(y, offset) & ~3, 4)
        elif sub == 0xDA: data = m.r(add(y, offset) & ~1, 2)
        elif sub == 0xDB: data = m.r(add(y, offset), 1)
        elif sub == 0xDC: offset = add(offset, y)
        elif kind == 15:
            if y > 4096: raise TooLong
            copy(m, x, offset, y)

def copy(m, to, frm, size):             # upwards, words while both ends are aligned: shows when the two overlap
    to &= M
    if to + size > M or to >> 24 == 0 and not m.codes[0] <= to <= to + size <= m.codes[1]: return       # (to 0x00xxxxxx: all in the list, or nothing)
    i = 0
    while i < size:
        k = 4 if size - i >= 4 and not (to | frm) & 3 else 1
        m.st(to + i, k, m.r(frm + i, k)); i += k

def stray(r):                           # where a pointer that is not set yet leads: this program, its list and stack, the save states' program
    return r.choice([0x18000, 0x18800, 0x18810, 0x18820, 0x1BF80, 0xC000, 0xE000, 0xFFFFC, 0x38000, 0xFF8000]) + r.randrange(0, 0x7F)

def rnd_codes(r):
    """Lists that keep mostly to a small window, so that codes meet each other's values; nesting beyond 32 is not made"""
    val = lambda: r.choice([0, 1, 2, 5, 0x80, 0xFFFF, 0x8000, 0x7FFFFFFF, 0x80000000, M, r.getrandbits(32), r.getrandbits(8)])
    small = lambda: r.randrange(0, 0x60)
    adr = lambda: WIN + r.randrange(0, 0x40)
    out, depth = [], 0
    for _ in range(r.randrange(1, 30)):
        k = r.choice([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 'C0', 'C4', 'C5', 'C6', 'D0', 'D0', 'D0', 'D1', 'D1', 'D2', 'D3', 'D4', 'D5', 'D6', 'D7', 'D8',
                      'D9', 'DA', 'DB', 'DC', 'E', 'F', 'junk', 'ptr'])
        if r.random() < .04: out += [(0xD3000000, stray(r)), (r.choice([0x00000000, 0x10000000, 0x20000000, 0xD6000000, 0xD7000000, 0xD8000000]), small())]
        elif r.random() < .02: out.append(r.choice([(0xC6000000, stray(r)), (0xF0000000 | stray(r), r.randrange(0, 40)), (stray(r), val())]))
        if k in (0, 1, 2): out.append((k << 28 | r.choice([adr(), small()]), val()))
        elif k in (3, 4, 5, 6) and depth < 28: out.append((k << 28 | r.choice([0, adr(), adr()]), val())); depth += 1
        elif k in (7, 8, 9, 10) and depth < 28: out.append((k << 28 | r.choice([0, adr(), adr()]), r.choice([0, 0xFF00, 0xFFFF, 0x00FF, r.getrandbits(16)]) << 16 | val() & 0xFFFF)); depth += 1
        elif k == 11: out.append((k << 28 | adr(), 0))
        elif k == 'ptr': a = adr() & ~3; out += [(a, WIN + 4 * r.randrange(0, 16)), (0xB0000000 | a, 0)]
        elif k == 'C0': out.append((0xC0000000, r.randrange(0, 5)))
        elif k == 'C4': out.append((0xC4000000, 0))
        elif k == 'C5' and depth < 28: m = r.choice([1, 3, 7, 0xFFFF]); out.append((0xC5000000, (r.getrandbits(3) & m) << 16 | m)); depth += 1
        elif k == 'C6': out.append((0xC6000000, adr()))
        elif k in ('D0', 'D1', 'D2'): out.append((int(k, 16) << 24, 0)); depth = max(depth - 1, 0) if k == 'D0' else depth
        elif k == 'D3': out.append((0xD3000000, r.choice([0, adr(), adr()])))
        elif k in ('D4', 'D5'): out.append((int(k, 16) << 24, val()))
        elif k in ('D6', 'D7', 'D8', 'D9', 'DA', 'DB'): out.append((int(k, 16) << 24, r.choice([adr(), small()])))
        elif k == 'DC': out.append((0xDC000000, r.choice([4, 8, small(), M - 3])))
        elif k == 'E':
            n = r.randrange(0, 30); out.append((0xE0000000 | adr(), n if r.random() < .95 else n + 500))
            out += [(r.choice([r.getrandbits(32), adr(), 0xD2000000]), r.getrandbits(32)) for _ in range((n + 7) // 8)]
        elif k == 'F': out.append((0xF0000000 | adr(), r.randrange(0, 40)))
        elif k == 'junk': out.append((r.choice([0xC3, 0xC7, 0xCB, 0xCF, 0xDD, 0xDE, 0xDF]) << 24, r.getrandbits(32)))
    return out

def check_run(lib, r, codes, frames=3, start=8, msg=(7, 6), hdr=ID):
    m = Mem(); m.prog = lib.prog; m.put(WIN, r.randbytes(WSZ).translate(MIX))
    m.w(HDR + 12, 4, hdr); m.w(MSG, 4, msg[0]); m.w(MSG + 4, 4, msg[1])
    m.put(LIST, struct.pack('<4I', ID, len(codes), start, r.choice([0, 5, M])) + b''.join(struct.pack('<2I', *c) for c in codes))
    def peek(a, n): return ctypes.string_at(lib.base + a, n)
    for a, v in runs(m.b): ctypes.memmove(lib.base + a, v, len(v))
    bad = None
    try:
        for f in range(frames):
            model(m)
            lib.run7()
            if ctypes.c_uint.in_dll(lib, 'emu_err').value: bad = 0; break
            bad = next((a for a, v in runs(m.b) if peek(a, len(v)) != v), None)
            if bad is None and (peek(0x18000, 0x800) != lib.prog or peek(0xC000, 0x4000) != bytes(0x4000) or peek(LIST + 16 + 8 * len(codes), 64) != bytes(64)): bad = 0      # this program, the save states', behind the list
            if bad is not None: break
    except TooLong: return None
    finally:
        for a, v in runs(m.b): ctypes.memset(lib.base + a, 0, len(v))
    return bad is None and [m]

def single_codes(lib):
    """Each code type by hand: the list, then what the window's bytes must be (no model)"""
    W = WIN; p = lambda *w: struct.pack(f'<{len(w)}I', *w)
    base = p(0x11223344, 0x55667788, 0x99AABBCC, 0) + bytes(48)
    def t(name, codes, at, want, frames=1):
        ctypes.memmove(lib.base + W, base, 64)
        l = p(ID, len(codes), 8, 0) + b''.join(p(*c) for c in codes); ctypes.memmove(lib.base + LIST, l, len(l))
        for _ in range(frames): lib.run7()
        got = ctypes.string_at(lib.base + W + at, len(want))
        if got != want: return f'{name}: {got.hex()} not {want.hex()}'
    o = 0xD3000000; w = lambda k, a, y: (k << 28 | (W + a), y); P = (W + 0x10, 1)   # P: a mark behind a condition
    yes, no = p(1), p(0)
    tests = [
     t('0', [w(0, 16, 0xDEADBEEF)], 16, p(0xDEADBEEF)), t('1', [w(1, 18, 0xFFFFBEEF)], 16, p(0xBEEF0000)), t('2', [w(2, 17, 0xFFFFFFEF)], 16, p(0xEF00)),
     t('0+offset', [(o, W), (0x10, 7)], 16, p(7)),
     *[t(f'{k:X} {y:X}', [w(k, 0, y), P], 16, yes if ok else no) for k, y, ok in [(3, 0x11223345, 1), (3, 0x11223344, 0), (4, 0x11223343, 1), (4, 0x11223344, 0),
        (5, 0x11223344, 1), (5, 0x11223345, 0), (6, 0x11223345, 1), (6, 0x11223344, 0), (3, 0xF0000000, 1), (4, 0xF0000000, 0), (7, 0x3345, 1), (7, 0x3344, 0), (8, 0x3343, 1),
        (8, 0x3344, 0), (9, 0x3344, 1), (9, 0xFF000044, 1), (9, 0x00FF3300, 1), (9, 0xFF003344, 0), (10, 0x3344, 0), (10, 0x3345, 1)]],
     t('address 0: the offset', [(o, W + 4), (0x50000000, 0x55667788), (0xD0000000, 0), (o, 0), P], 16, yes),
     t('nested', [w(5, 0, 0), w(5, 0, 0x11223344), P, (0xD0000000, 0), P, (0xD0000000, 0), (W + 0x14, 2)], 16, p(0, 2)),
     t('B', [w(0, 0, W + 8), w(11, 0, 0), (8, 5)], 16, p(5)),
     t('C0 D1', [(0xC0000000, 3), (0xD5000000, 9), (0xD6000000, W + 16), (0xD1000000, 0)], 16, p(9, 9, 9, 9, 0)),
     t('C0 D2', [(0xC0000000, 1), (0xD5000000, 9), (0xD6000000, W + 16), (0xD2000000, 0), (0xD6000000, W + 0x1C)], 16, p(9, 9, 0, 0)),
     t('C5', [(0xC5000000, 0x00010003), (o, W), (0xD9000000, 16), (0xD4000000, 1), (0xD6000000, 16)], 16, p(2), 8),
     t('C6', [(o, 0x1234), (0xC6000000, W + 16)], 16, p(0x1234)), t('C4', [(0xC4000000, 0), (0xC6000000, W + 16)], 16, p(LIST + 16)),
     t('D7', [(0xD5000000, 0x12345), (0xD7000000, W + 16), (0xD7000000, W + 16)], 16, p(0x23452345, 0)),
     t('D8', [(0xD5000000, 0x12345), (0xD8000000, W + 16), (0xD8000000, W + 16)], 16, p(0x4545)),
     t('D9', [(0xD9000000, W + 4), (0xD6000000, W + 16)], 16, p(0x55667788)), t('DA', [(0xDA000000, W + 6), (0xD6000000, W + 16)], 16, p(0x5566)),
     t('DB', [(0xDB000000, W + 7), (0xD6000000, W + 16)], 16, p(0x55)), t('DC', [(o, W), (0xDC000000, 8), (0xDC000000, 8), (0, 3)], 16, p(3)),
     t('E', [w(14, 16, 7), (0x04030201, 0xFF070605), (W + 0x18, 1)], 16, bytes([1, 2, 3, 4, 5, 6, 7, 0, 1])),
     t('E false', [w(5, 0, 0), w(14, 16, 7), (0xD0000000, 0), P], 16, no), t('F', [(o, W), w(15, 16, 6)], 16, base[:6] + bytes(2)),
    ]
    ctypes.memset(lib.base + W, 0, 64)
    return [x for x in tests if x], len(tests)

def name_sum(path):                     # docs/cheat-file.md: the path as bytes, the sum of its name
    n = path.rsplit(b'/', 1)[-1]; n = n.rsplit(b'.', 1)[0] if b'.' in n else n; s = 0
    for b in n: s = (s * 33 + b) & M
    return s
TSV = [(int(a, 16), b.encode()) for a, b in (l.rstrip('\n').split('\t') for l in (HERE / 'name-check.tsv').read_text(encoding='utf-8').splitlines() if l[:1] not in '#')]

def rnd_name(r):
    """The path the Pocket gives: b'' none; up to 256 bytes, then with no 0 behind it"""
    k = r.random()
    if k < .15: return b''
    if k < .4: return b'/Assets/nds/common/' + r.choice(TSV)[1]
    a = [b'a', b'Z', b' ', b'.', b'.', b'(', b'\xc3\xa9', b'\xff', b'\x80', b'-', b'1']
    w = lambda n: b''.join(r.choice(a) for _ in range(n))
    p = b'/' + b''.join(w(r.randrange(1, 9)) + b'/' for _ in range(r.randrange(0, 4))) + w(r.randrange(1, 30)) + r.choice([b'.nds', b'.NDS', b'', b'.'])
    if r.random() < .2: p = b'/' + b'd' * (256 - 1 - len(p)) + p
    return p[:256]

def rnd_file(r, nsum):
    """A Cheat Manager file, whole or damaged, its header copy, and the codes the model expects (None: cheats stay off)"""
    ids = ['ADME', 'ADME.0', 'ADME.1', 'ADME.2', 'ADMP', 'CPUE', 'ADME.12']
    games = [[r.choice(ids), r.choice([0, 0, 0, 0x1234, nsum, nsum]), rnd_codes(r) + [(0xD2000000, 0)] if r.random() > .1 else []] for _ in range(r.randrange(0, 7))]
    if r.random() < .05 and games: games[0][2] = [(r.getrandbits(32) & 0x3FFFFFFF, i) for i in range(r.choice([1725, 1726, 1727]))]
    for g in games:                     # NitroHax's C1 and C2, and E data that looks like them
        k = r.random(); c = [(r.choice([0xC1000002, 0xC2000000, 0xC2000001]), 16), (0xE12FFF1E, 0), (0x02000000, 1)]
        if k < .1: g[2][:0] = c
        elif k < .3: n = r.randrange(9, 25); g[2][:0] = [(0xE2001000, n)] + c + [(0, 0)] * ((n + 7) // 8 - 3) if n > 16 else [(0xE2001000, n)] + c[:2]
    head = 32 * (1 + len(games)); body = b''; tab = b''
    names = head + sum(8 * len(g[2]) for g in games)
    for g, chk, c in games:
        w = b''.join(struct.pack('<2I', *x) for x in c)
        tab += g.encode().ljust(12, b'\0') + struct.pack('<5I', chk, head + len(body), len(c), sum(struct.unpack(f'<{2 * len(c)}I', w)) & M, names); body += w
    f = bytearray(struct.pack('<4s4s3I', b'CHT1', b'NDS\0', 32, len(games), names + 4).ljust(32, b'\0') + tab + body + b'n\0\0\0')
    if len(f) > 0x6000 or r.random() < .35:
        k = r.randrange(10); o = 32 + 32 * r.randrange(max(len(games), 1))
        if k == 0: f[r.randrange(8)] ^= 1 << r.randrange(8)
        elif k == 1: struct.pack_into('<I', f, r.choice([8, 12, 16]), r.choice([0, 1, 33, len(f) + 4, 0x10000000, M, M - 3]))
        elif k == 2 and games: struct.pack_into('<I', f, o + r.choice([16, 20]), r.choice([0, 1, 2, len(f), 0x20000000, M, 0x7FFFFFFC]))
        elif k == 3 and body: f[head + r.randrange(len(body))] ^= 1 << r.randrange(8)
        elif k == 4: f = bytearray()
        elif k == 5: f = f[:r.randrange(len(f))]
        elif k == 6: struct.pack_into('<I', f, 16, r.randrange(head, len(f)) & ~3)        # a length that cuts codes off
    return bytes(f[:0x6000]), r.choice([0, 1, 1, 2, 3, 10, 255])

def model_read(f, code, rev, nsum):
    f = f.ljust(0x8000, b'\0'); u = lambda o: struct.unpack_from('<I', f, o)[0]
    tab, cnt, ln = u(8), u(12), u(16)
    if f[:8] != b'CHT1NDS\0' or ln > 0x6000 or tab % 4 or tab + 32 * cnt > ln: return None
    own = (lambda e: nsum != 0 and u(e + 12) == nsum)                       # this copy's, whatever its code
    plain = lambda w: (lambda e: f[e:e + 16] == w.encode().ljust(16, b'\0') and u(e + 20) != 0)   # (one without codes: passed over)
    for fits in [own] + ([plain(f'{code}.{rev}')] if rev <= 9 else []) + [plain(code)]:
        for e in range(tab, tab + 32 * cnt, 32):
            if fits(e):
                o, n = u(e + 16), u(e + 20)
                if o % 4 or n == 0 or n > 1726 or o + 8 * n > ln: return None
                w = struct.unpack_from(f'<{2 * n}I', f, o)
                i = 0
                while i < n:                    # C1, C2 with their data: no cheats; E's data is none of them
                    if w[2 * i] >> 24 in (0xC1, 0xC2): return None
                    i += 1 + (-(-w[2 * i + 1] // 8) if w[2 * i] >> 28 == 14 else 0)
                return w if sum(w) & M == u(e + 24) else None
    return None

def check_read(lib, r):
    B = lib.base; name = rnd_name(r); nsum = name_sum(name); f, rev = rnd_file(r, nsum); prog = r.randbytes(0x800); want = model_read(f, 'ADME', rev, nsum)
    put = lambda a, d: ctypes.memmove(B + a, d, len(d)); get = lambda a, n: ctypes.string_at(B + a, n)
    ctypes.memset(B + SRAM9, 0xAA, 0x4000); put(FILE9, f.ljust(0x8000, b'\0')); put(NAME9, name.ljust(256, b'\0') + b'zz.z'); put(PROG9, prog); put(HDR + 12, b'ADME'); put(HDR + 0x1E, bytes([rev])); put(CTL, bytes(4)); fw = r.choice([0, 0, 1, 2, 3]); put(CTL - 4, bytes([fw, 0, 0, 0])); first = struct.pack('<I', 0 if fw & 2 else 8)
    again = r.random() < .3
    if again:                           # the DS started again: the codes read before stay, whatever the SDRAM holds now
        put(CTL, struct.pack('<I', 1 << 22)); old = r.choice([b'ADME', b'ADMP']); put(LIST9, old + struct.pack('<3I', 3, 1, 77))
        if old == b'ADME':
            before = get(SRAM9, 0x3E00); lib.read9(); after = get(SRAM9, 0x3E00)         # (above: the reader's stack)
            return after == prog + before[0x800:0x808] + first + before[0x80C:] and get(CTL, 4) == struct.pack('<I', 1 << 22)
    lib.read9()
    if ctypes.c_uint.in_dll(lib, 'emu_err').value: return False
    if get(FILE9, 4) != bytes(4): return False
    if want is None: return get(CTL + 3, 1) == b'\0' and get(LIST9, 12) == bytes(12)
    return get(CTL + 3, 1) == b'\x10' and get(SRAM9, 0x800) == prog and get(LIST9, 16 + 4 * len(want)) == b'ADME' + struct.pack('<I', len(want) // 2) + first + bytes(4) + struct.pack(f'<{len(want)}I', *want) and get(LIST9 + 16 + 4 * len(want), 8) == b'\xAA' * 8

def suite(lib, n, seed, say=False):
    bad, cnt = single_codes(lib)
    if say: print(f'{cnt} hand-made cases of every code type: {"PASS" if not bad else bad}')
    if bad: return False
    r = random.Random(seed); done = long = effect = 0
    for i in range(n):
        c = rnd_codes(r); k = r.random()
        ok = check_run(lib, r, c) if k < .8 else check_run(lib, r, c, 3, r.choice([0, 5, 6, 7]), r.choice([(7, 6), (7, 6), (7, 2), (4, 6), (0, 0)]), r.choice([ID, ID, ID + 1]))
        if ok is None: long += 1; continue
        done += 1
        if not ok:
            if say: print('FAIL: run7, case', i, [f'{a:08X} {b:08X}' for a, b in c])
            return False
    if say: print(f'{done} random lists, 3 frames each, as the model ({long} endless ones left out): PASS')
    bad = [p for w, p in TSV if name_sum(p) != w]
    if say: print(f'name-check.tsv, {len(TSV)} names: {"PASS" if not bad else bad}')
    if bad: return False
    for i in range(n // 4):
        if not check_read(lib, r):
            if say: print('FAIL: read9, case', i)
            return False
    if say: print(f'{n // 4} random files, whole and damaged: PASS')
    return True

def count(path):
    """tools/ds/cheatfile.py's text list, its first plain game: what a frame costs"""
    c = []
    for line in Path(path).read_text().splitlines():
        if line.startswith('['): c = []                 # (the last game's)
        elif line[:1] not in '#' and line.strip(): c.append(tuple(int(w, 16) for w in line.split()[:2]))
    with tempfile.TemporaryDirectory() as t:
        lib = build(Path(t)); n = {k: ctypes.c_ulong.in_dll(lib, 'emu_' + k) for k in ('ins', 'jumps', 'win', 'main', 'io')}
        l = struct.pack('<4I', ID, len(c), 8, 0) + b''.join(struct.pack('<2I', *x) for x in c); ctypes.memmove(lib.base + LIST, l, len(l)); lib.run7()
        print(f'{len(c)} codes: {n["ins"].value} instructions, {n["jumps"].value} jumps, data: {n["win"].value} in the window, {n["main"].value} in RAM, {n["io"].value} I/O')

def job(j):
    """One part: (mutant or None, runs, seed) -> its text and verdict"""
    mut, n, seed = j; out = io.StringIO()
    with tempfile.TemporaryDirectory() as t, contextlib.redirect_stdout(out):
        lib = build(Path(t), mut)
        try: ok = suite(lib, n, seed, not mut)
        except Exception as e: ok = False; print(repr(e))
    return j, ok, out.getvalue()

if __name__ == '__main__':
    ap = argparse.ArgumentParser(); ap.add_argument('--n', type=int, default=20000); ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--mutate', action='store_true'); ap.add_argument('--jobs', type=int, default=3)
    ap.add_argument('--count')
    a = ap.parse_args(); bad = []
    if a.count: sys.exit(count(a.count))
    parts = [(None, a.n // a.jobs, a.seed + i) for i in range(a.jobs)] + [(k, 4000, a.seed) for k in (MUT if a.mutate else ())]
    with multiprocessing.Pool(a.jobs) as pool:
        for (mut, n, seed), ok, text in pool.imap_unordered(job, parts, 1):
            if mut: print(f'planted bug {mut}: {"MISSED" if ok else "caught"}', flush=True)
            else: print(f'seed {seed}:\n{text}', end='', flush=True)
            if ok == bool(mut): bad.append(mut or seed)
    sys.exit(f'FAIL: {bad}' if bad else print('PASS'))
