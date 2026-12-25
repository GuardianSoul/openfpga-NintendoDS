/* test.py: the built programs (nds_cheat.bin) on a small ARM interpreter: ARMv4 as the two programs use it, an error (emu_err)
   at anything else, at an endless run and when a register does not come back as it was. Counts instructions and accesses */
#include <stdio.h>
#include <setjmp.h>
typedef unsigned char u8; typedef unsigned int u32; typedef unsigned long u64;
extern u8* mem;
u64 emu_ins, emu_jumps, emu_win, emu_main, emu_io;            /* instructions; taken jumps (two words fetched for nothing); data accesses: the SRAM window, main RAM and WRAM, I/O */
u32 emu_err, emu_say;
static jmp_buf out;
static u32 r[16], n, z, c, v;
#define L(a) (*(u32*)(mem + (u32)(a)))
/* 0x00xxxxxx as the core has it for the ARM7 (nds_fabric's T_BIOS7, T_BOOT, ch_a), again every 0x20000: the BIOS, where nothing is
   written; 0xC000 the save states' program; 0x18000 and 0x1C000 this one's 16 KiB */
static u32 at7(u32 a) { if (a >> 24) return a; a &= 0x1FFFF; return (a & 0x18000) == 0x18000 ? a & ~0x4000u : a; }
static int ro(u32 a) { return !(a >> 24) && (a & 0x18000) != 0x18000 && (a & 0x1C000) != 0xC000; }
static void cnt(u32 a) { if (a >> 16 == 1) emu_win++; else if (a >> 24 == 4) emu_io++; else emu_main++; }
static u32 ror(u32 x, u32 s) { s &= 31; return s ? x >> s | x << (32 - s) : x; }
static void die(const char* s, u32 pc, u32 i) { if (emu_say) fprintf(stderr, "emu: %s at %08x: %08x\n", s, pc, i); emu_err = 1; longjmp(out, 1); }
static u32 shifted(u32 i, u32* co)                 /* operand 2 as a register */
{
    u32 x = r[i & 15], t = i >> 5 & 3, s, byreg = i >> 4 & 1;
    if (byreg) { if ((i & 15) == 15) x += 4; s = r[i >> 8 & 15] & 255; if (!s) { *co = c; return x; } }
    else { s = i >> 7 & 31; if (!s) { if (t == 0) { *co = c; return x; } if (t == 3) { *co = x & 1; return c << 31 | x >> 1; } s = 32; } }
    if (t == 0) { *co = s <= 32 ? (u64)x << s >> 32 & 1 : 0; return s < 32 ? x << s : 0; }
    if (t == 1) { *co = s <= 32 ? (u64)x >> (s - 1) & 1 : 0; return s < 32 ? x >> s : 0; }
    if (t == 2) { if (s > 31) { *co = x >> 31; return (int)x >> 31; } *co = x >> (s - 1) & 1; return (int)x >> s; }
    x = ror(x, s); *co = x >> 31; return x;
}
static int cond(u32 k)
{
    u32 t;
    switch (k >> 1) { case 0: t = z; break; case 1: t = c; break; case 2: t = n; break; case 3: t = v; break;
        case 4: t = c && !z; break; case 5: t = n == v; break; case 6: t = !z && n == v; break; default: return 1; }
    return k & 1 ? !t : t;
}
static void run(u32 pc)                            /* until it returns to 0xFFFFFFF0 */
{
    u32 next = pc;
    for (u64 lim = 0; pc != 0xFFFFFFF0; lim++)
    {
        emu_jumps += pc != next; next = pc + 4;
        u32 i = L(pc), at = pc; pc += 4; r[15] = at + 8; emu_ins++;
        if (lim > 4000000) die("endless", at, i);
        if (i >> 28 == 15) die("unconditional space", at, i);
        if (!cond(i >> 28)) continue;
        u32 rn = i >> 16 & 15, rd = i >> 12 & 15, op = i >> 21 & 15, s = i >> 20 & 1;
        if ((i & 0x0FFFFFD0) == 0x012FFF10) { u32 to = r[i & 15]; if (i & 32) r[14] = pc; if (to & 1) die("thumb", at, i); pc = to; continue; }
        if ((i & 0x0FFF0FF0) == 0x016F0F10 && at >> 24 == 6) { r[rd] = r[i & 15] ? __builtin_clz(r[i & 15]) : 32; continue; }   /* CLZ: the ARM9's reader only */
        if ((i & 0x0E000000) == 0x0A000000) { if (i >> 24 & 1) r[14] = pc; pc = at + 8 + ((int)(i << 8) >> 6); continue; }
        if ((i & 0x0F000010) == 0x0E000010) continue;                          /* CP15: the caches */
        if ((i & 0x0FC000F0) == 0x00000090) { u32 x = r[i & 15] * r[i >> 8 & 15] + (i >> 21 & 1 ? r[rd] : 0); r[rn] = x; if (s) { n = x >> 31; z = !x; } continue; }
        if ((i & 0x0E000090) == 0x00000090)
        {   /* halfwords and signed loads */
            u32 k = i >> 5 & 3, off = i >> 22 & 1 ? (i >> 4 & 0xF0) | (i & 15) : r[i & 15], up = i >> 23 & 1, pre = i >> 24 & 1, b = r[rn];
            u32 e = up ? b + off : b - off, a = pre ? e : b;
            if (!k || (!s && k != 1)) die("swp, ldrd or strd", at, i);
            a = at7(a); cnt(a);
            if (!s && !ro(a)) *(unsigned short*)(mem + (a & ~1u)) = r[rd];
            if (!pre || i >> 21 & 1) r[rn] = e;
            if (s) { u32 h = *(unsigned short*)(mem + (a & ~1u)); if (k == 1 && a & 1) h = ror(h, 8); r[rd] = k == 1 ? h : k == 2 ? (u32)(signed char)mem[a] : (u32)(short)h; }
            continue;
        }
        if ((i & 0x0C000000) == 0)
        {
            u32 co = c, b, a = r[rn], x, w = 1, imm = i >> 25 & 1;
            if (!s && op >= 8 && op < 12) die("msr or mrs", at, i);
            if (imm) { u32 q = i >> 7 & 30; b = ror(i & 255, q); if (q) co = b >> 31; } else b = shifted(i, &co);
            if (!imm && i >> 4 & 1 && rn == 15) a += 4;
            u64 t; u32 ar = 1, vv = v;
#define ADD(p, q, k) (t = (u64)(p) + (q) + (k), x = t, vv = (~((p) ^ (q)) & ((p) ^ x)) >> 31, co = t >> 32)
            switch (op) {
                case 0: case 8: x = a & b; ar = 0; break;  case 1: case 9: x = a ^ b; ar = 0; break;
                case 2: case 10: ADD(a, ~b, 1); break;     case 3: ADD(b, ~a, 1); break;
                case 4: case 11: ADD(a, b, 0); break;      case 5: ADD(a, b, c); break;
                case 6: ADD(a, ~b, c); break;              case 7: ADD(b, ~a, c); break;
                case 12: x = a | b; ar = 0; break;         case 13: x = b; ar = 0; break;
                case 14: x = a & ~b; ar = 0; break;        default: x = ~b; ar = 0; }
            if (op >= 8 && op < 12) w = 0;
            if (s && !(w && rd == 15)) { n = x >> 31; z = !x; c = co; if (ar) v = vv; }
            if (w) { if (rd == 15) pc = x & ~3u; else r[rd] = x; }
            continue;
        }
        if ((i & 0x0C000000) == 0x04000000)
        {
            u32 co, off = i >> 25 & 1 ? shifted(i, &co) : i & 0xFFF, up = i >> 23 & 1, pre = i >> 24 & 1, b = r[rn], e = up ? b + off : b - off, a = pre ? e : b, x = 0;
            if ((i & 0x02000010) == 0x02000010) die("undefined", at, i);
            a = at7(a); cnt(a);
            if (!s) { if (ro(a)) ; else if (i >> 22 & 1) mem[a] = r[rd]; else L(a & ~3u) = r[rd]; }
            else x = i >> 22 & 1 ? mem[a] : ror(L(a & ~3u), 8 * (a & 3));
            if (!pre || i >> 21 & 1) r[rn] = e;
            if (s) { if (rd == 15) pc = x & ~3u; else r[rd] = x; }
            continue;
        }
        if ((i & 0x0E000000) == 0x08000000)
        {
            u32 k = __builtin_popcount(i & 0xFFFF), up = i >> 23 & 1, b = r[rn], a = up ? b : b - 4 * k, e = up ? b + 4 * k : a;
            if (i >> 22 & 1) die("ldm ^", at, i);
            if ((i >> 24 & 1) == up) a += 4;                                   /* IB, DA */
            u32 wb = i >> 21 & 1; if (wb && s) r[rn] = e;
            for (u32 j = 0; j < 16; j++) if (i >> j & 1) { u32 q = at7(a); cnt(q); if (s) { if (j == 15) pc = L(q) & ~3u; else r[j] = L(q); } else if (!ro(q)) L(q) = r[j]; a += 4; }
            if (wb && !s) r[rn] = e;
            continue;
        }
        die("unknown", at, i);
    }
}
static void go(u32 pc, u32 sp, u32 lr, u32 first, u32 last)      /* registers first to last must come back as they were */
{
    if (setjmp(out)) return;
    emu_err = 0;
    for (u32 i = 0; i < 15; i++) r[i] = 0xA5000000 + i;
    r[13] = sp; r[14] = lr; run(pc);
    for (u32 i = first; i <= last; i++) if (r[i] != 0xA5000000 + i) die("a register changed", pc, i);
}
void run7(void) { go(0x18000, 0x7F00, 0xFFFFFFF4, 0, 7); }        /* from sw/savestate/entry7.s; back with subs pc, lr, #4 */
void read9(void) { go(0x06843FC4, 0x027C0000, 0xFFFFFFF0, 0, 12); }     /* as sw/cheats/hook9.s calls it */
