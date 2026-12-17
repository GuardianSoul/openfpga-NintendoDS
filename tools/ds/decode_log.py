#!/usr/bin/env python3
"""Decode the DS core's log (Saves/nds/common/nds-log.bin, rtl/pocket/core_top_ds.sv).

    decode_log.py nds-log.bin [--dump-json OUT]   (0x0208: OUT gets the RAM dump for tools/ds/golem_ramcmp.py)

128 words: 0-7 APF side (magic NDS1, sizes, ms since start-up), 8-15 the DS
(magic NDS2, frames, retired instructions and last PC per CPU), 16-21 the
ROM cache, 22 seconds of history, 32-127 the per-second history ring. The Pocket's save may lag by one word or drop word 0; the magics find the start.

Version 0x0204 (RC10f's 3D log; core_top_ds g_log and nds_gpu3d g_dbg at 19d92a57e / b24a154f5), words 16-21 and
28-31 = nds_gpu3d's per-raster-frame words 0-9, each its own CDC send (so the ten can straddle a frame start):
  0 {restart, end-of-line records read 8, 2'0, busy clk 21}     1 {3'0, vertices 13, 4'0, polygons 12} (last swap)
  2 {pixels 17, 6'0, most pixels in one span 9}                 3 {4'0, store count 12, 4'0, widest span 12}
  4-8 {blocks 16, longest wait 16} for texture slots 0-3 and the palette   9 {checksum lines 0-63, whole frame}
(every counter saturates). Per second, three words at 32 + 3 (s mod 32) (h_next steps 32, 35 .. 125, then 32):
  A {swaps 6, restarts 6, most busy clk >> 12 (9), longest wait >> 6 (8, 255 = over 16,383), its kind 3}
  B {frames whose lines 0-63 checksum changed 6, most polygons 12, widest span >> 4 (8), most pixels >> 11 (6)}
  C {2D late lines 16, 3D late lines 16}
Version 0x0205 (claude/rc11clog-waits): words 3 and 8 are the store fetcher's waits per frame, clocks >> 6 (16 bits,
saturating): 3 {fetcher waiting for the 3D ring's room, fetcher waiting for the loader}, 8 {loader waiting for its
PSRAM grant, the ring's SDRAM write waiting for its grant}; per second, B's widest-span field is the most ring-room
wait in a frame in 8,192s, and the palette (kind 4) is gone. The trimmed card (0e9023248, same version) also sends 0
for frame words 2 (pixels) and 9 (checksums) and per second for B's checksum-change and pixels fields: shown as not
recorded ('-').
Version 0x0206 (the swap card, claude/rc11clog-phase): decode_v6. Version 0x0209 (the write-watch card,
claude/rc11clog-wwatch): decode_v6 plus decode_wwatch (log words 174-182). Version 0x0207 (the mix card, claude/rc11clog-mix b6d1c9ea0):
the same with frame words 4-7 the GX commands written by class, words 23/24 (VRAMCNT before) the last GX poster and
the one at 32K entries ({DMA source, 1} or {ARM9 PC, 0}); the raster phases, pixel and span classes and the store's
loaded count are 0 (0x0208, the RAM-dump card claude/rc11clog-ramdump: the same, plus words 128-255: decode_dump);
words 25-27 (the 2D late lines before) the frame (+1) of the first list past 20,000 entries, the
first restart and the first spill-ring full; frame word 9's high half and per second B's last 8 bits the clocks a GX
write was held.
The older decoders read a 0x0203 / 0x0204 history as ARM9 / ARM7 rates: A's top half (swaps << 10) shows as
"62.9 ARM9 MIPS" at 60 swaps a second, and the three words as a 3-second cycle. Those logs carry no CPU rate.
"""
import struct
import sys


def main():
    d = open(sys.argv[1], 'rb').read()
    w = list(struct.unpack('<%dI' % (len(d) // 4), d[:len(d) // 4 * 4]))
    lag = next((k for k in range(3) if k < len(w) and w[k] == 0x4E445331), None)
    if lag is None:
        # the Pocket's save can also drop word 0 (the NDS1 magic, as in
        # docs/sd-probe.md): place the words by the NDS2 magic (word 8)
        k2 = next((k for k in range(5, 11) if k < len(w) and w[k] == 0x4E445332), None)
        if k2 is None:
            sys.exit('no NDS1/NDS2 magic: %s' % ' '.join('%08x' % x for x in w[:10]))
        lag = k2 - 8
        print(f"(log shifted by {-lag} word(s): placed by the NDS2 magic)")
    w = w[lag:] + [0] * lag if lag >= 0 else [0x4E445331] * -lag + w
    if len(w) > 127 and (w[1] >> 16) in (0x0206, 0x0207, 0x0208, 0x0209):
        decode_v6(w)
        if (w[1] >> 16) == 0x0208:
            decode_dump(w)
        if (w[1] >> 16) == 0x0209:
            decode_wwatch(w)
            if '--dump-json' in sys.argv:
                dump_json(w, sys.argv[sys.argv.index('--dump-json') + 1])
        return
    if len(w) > 127 and (w[1] >> 16) in (0x0203, 0x0204, 0x0205):
        decode_v4(w)
        return
    if len(w) > 127 and (w[1] >> 16) == 0x0202:
        decode_v3(w)
        return
    print(f"APF:   ms since start-up {w[3]}, FIFO overflow {w[2] & 1}")
    print(f"       ROM {w[4]} bytes, BIOS9 {w[5]}, BIOS7 {w[6]}, firmware {w[7]}")
    if w[8] != 0x4E445332:
        print(f"DS words missing (word 8 = {w[8]:08x})")
    else:
        print(f"DS:    running {w[14] & 1}, frames {w[9]}, retired ARM9 {w[10]} ARM7 {w[11]}")
        print(f"       last PC ARM9 {w[12]:08x} ARM7 {w[13]:08x}")
        print(f"       layout {w[15] >> 16 & 3}, stacked-buffer underruns {w[15] & 0xFFFF}")
    print(f"cache: ROM size seen {w[16]}, ready {w[17] & 1}, fail {w[17] >> 1 & 1}")
    print(f"       lookups {w[18]}, APF commands {w[19]}, blocks {w[20]}, ms waiting {w[21]}")
    print(f"sound: steps started late {w[23]}, longest memory access {w[24]} clk_sys cycles"
          f" ({w[24] / 67.03:.1f} us; a step has 2,048)")
    print(f"display: DS lines not drawn in time {w[25]}, most in one frame {w[26] >> 16},"
          f" last at line {w[26] & 0x1FF} of frame {w[27]}")
    v2 = len(w) > 31 and (w[1] >> 16) == 0x0201   # RC9d's log (core_top_ds g_log, words 28-31, the history's ROM-cache waits)
    if v2:
        gmin = w[29] & 0xFFFF
        print(f"bridge FIFO: words dropped {w[28] >> 16}{'+' if w[28] >> 16 == 0xFFFF else ''}, most waiting {w[29] >> 24 & 0x7F} of 64,"
              f" shortest gap between ROM-cache words {'none seen' if gmin == 0xFFFF else f'{gmin} clk_74a ({gmin / 74.25:.2f} us)'},"
              f" words under 40 clk after the last {w[29] >> 16 & 0xFF}{'+' if (w[29] >> 16 & 0xFF) == 255 else ''}")
        print(f"APF:   ROM-cache fetch commands {w[30] & 0xFFFF} (errors {w[28] & 0xFF}), direct target commands"
              f" {w[30] >> 16} (errors {w[28] >> 8 & 0xFF})")
        print(f"ROM cache: longest single wait for an APF fetch {(w[31] & 0xFFFF) * 4096 / 67.03e3:.1f} ms, at DS frame"
              f" {w[31] >> 16} (mod 65,536)")
    # per-second history: words 32..127, a ring of the last 96 seconds (60 DS
    # frames each), {ARM9, ARM7} retired instructions in 1,024s
    secs = w[22] if len(w) > 127 else 0
    if secs:
        n = min(secs, 96)
        if v2:
            print(f"history: {secs} seconds, the last {n} (ARM9 M instructions; ROM cache waiting for APF fetches, ms;"
                  f" its longest single wait, ms; per second of DS time):")
            for k in range(secs - n, secs):
                h = w[32 + k % 96]
                print(f"  s{k:5d}  {(h >> 20) * 65536 / 1e6:6.2f}  {(h >> 10 & 0x3FF) * 65536 / 67.03e3:7.1f}"
                      f"  {(h & 0x3FF) * 65536 / 67.03e3:7.1f}")
            return
        print(f"history: {secs} seconds, the last {n} (ARM9 / ARM7 M instructions per second of DS time):")
        for k in range(secs - n, secs):
            h = w[32 + k % 96]
            print(f"  s{k:5d}  {(h >> 16) * 1024 / 1e6:6.2f} / {(h & 0xFFFF) * 1024 / 1e6:6.2f}")


def decode_v3(w):
    """RC9e's display log (core_top_ds g_log, version 0x0202): the display registers and per-second layer counts"""
    def h16(x): return f"{x >> 16 & 0xFFFF:04x}"
    def l16(x): return f"{x & 0xFFFF:04x}"
    lay = lambda d: ' '.join(n for b, n in ((8, 'BG0'), (9, 'BG1'), (10, 'BG2'), (11, 'BG3'), (12, 'OBJ')) if d >> b & 1)
    print(f"APF:   ms since start-up {w[3]}, FIFO overflow {w[2] & 1}")
    print(f"DS:    running {w[14] & 1}, frames {w[9]}, retired ARM9 {w[10]} ARM7 {w[11]}, last PC ARM9 {w[12]:08x}")
    for e, (dc, bl) in (('A', (w[16], w[20])), ('B', (w[17], w[21]))):
        print(f"engine {e}: DISPCNT {dc:08x} (mode {dc & 7}, BG0 {'3D' if dc & 8 else '2D'}, layers on: {lay(dc)},"
              f" windows {dc >> 13 & 7:03b}, display mode {dc >> 16 & 3}); BLDCNT {bl & 0x3FFF:04x} (effect {bl >> 6 & 3}),"
              f" EVY {bl >> 16 & 31}, MASTER_BRIGHT mode {bl >> 28 & 3} factor {bl >> 23 & 31}")
    print(f"       EVA/EVB A {w[28] & 31}/{w[28] >> 8 & 31}, B {w[28] >> 16 & 31}/{w[28] >> 24 & 31};"
          f" BG0CNT {l16(w[18])} BG1CNT {h16(w[18])} BG2CNT {l16(w[19])} BG3CNT {h16(w[19])} (engine A)")
    p = w[29] >> 16
    print(f"POWCNT1 {p:04x} (engine A on the {'top' if p >> 15 & 1 else 'bottom'} screen, 2D A {p >> 1 & 1}, 3D render {p >> 2 & 1},"
          f" geometry {p >> 3 & 1}, 2D B {p >> 9 & 1}), DISP3DCNT {w[29] & 0xFFFF:04x}")
    v = w[23] | w[24] << 32 | (w[30] >> 24) << 64
    print("VRAMCNT " + ' '.join(f"{'ABCDEFGHI'[k]}={v >> (8 * k) & 0xFF:02x}" for k in range(9)) +
          f", WRAMCNT {w[30] >> 22 & 3}; raster restarts {w[30] & 0xFFFFF}; last swap {w[31] >> 16 & 0xFFF} polygons,"
          f" {w[31] & 0x1FFF} vertices (RC9e: reads 0, the counts are cleared before the swap's pulse)")
    print(f"display: DS lines not drawn in time {w[25]}, most in one frame {w[26] >> 16}, last at line {w[26] & 0x1FF} of frame {w[27]}")
    secs = w[22]
    n = min(secs, 48)
    print(f"history: {secs} seconds, the last {n} (engine A's composite pixels by top layer and its non-black output, in"
          f" % of a second's pixels; raster drawn pixels in 16,384s; 3D swaps; R restart, L late 3D line):")
    print("      s  swaps  raster   BG0/3D   BG1   BG2   OBJ  backdrop  out-nonblack")
    # (the counters stop at 2^21 a second, 71 % of a full second's 2,949,120 pixels: 255 reads ">71")
    pc = lambda x: "  >71" if x == 255 else f"{x * 100 / 180:5.0f}"
    for k in range(secs - n, secs):
        a = w[32 + 2 * (k % 48)]; b = w[33 + 2 * (k % 48)]
        print(f"  s{k:5d}  {a >> 26:5d}  {a >> 18 & 0xFF:6d}  {pc(a >> 10 & 0xFF)}  {pc(b >> 24 & 0xFF)} {pc(b >> 16 & 0xFF)}"
              f" {pc(b >> 8 & 0xFF)} {pc(b & 0xFF)}     {pc(a >> 2 & 0xFF)}  {'R' if a & 2 else ' '}{'L' if a & 1 else ' '}")


def decode_v4(w):
    """RC9f / RC10f 3D log (core_top_ds g_log, version 0x0203 / 0x0204; nds_gpu3d g_dbg): the last raster frame and per second"""
    print(f"APF:   ms since start-up {w[3]}, FIFO overflow {w[2] & 1}")
    print(f"DS:    running {w[14] & 1}, frames {w[9]}, retired ARM9 {w[10]} ARM7 {w[11]}, last PC ARM9 {w[12]:08x}")
    v = w[23] | w[24] << 32
    vc = {k: v >> (8 * k) & 0xFF for k in range(8)}
    print("VRAMCNT " + ' '.join(f"{'ABCDEFGH'[k]}={vc[k]:02x}" for k in range(8)))
    # texture slot -> bank: a bank A-D enabled (bit 7) with MST 3 (texture) and OFS = the slot
    slot = {s: ''.join('ABCD'[k] for k in range(4) if vc[k] & 0x87 == 0x83 and vc[k] >> 3 & 3 == s) or '-' for s in range(4)}
    f0, f1, f2, f3 = w[16], w[17], w[18], w[19]
    print(f"last raster frame: busy {f0 & 0x1FFFFF} clk ({(f0 & 0x1FFFFF) / 1120380 * 100:.0f} % of a DS frame),"
          f" {'RESTARTED (still busy at frame start)' if f0 >> 31 else 'finished'}, end-of-line records read {f0 >> 23 & 0xFF}")
    v6 = (w[1] >> 16) == 0x0205       # RC11clog-waits: frame words 3 and 8 are the store fetcher's waits (clocks >> 6)
    print(f"       last swap {f1 & 0xFFF} polygons {f1 >> 16 & 0x1FFF} vertices" + ("" if v6 else f"; store count {f3 >> 16 & 0xFFF}"))
    if not v6:   # (0x0205, the trimmed waits card 0e9023248: frame words 2 and 9 are 0, not recorded)
        print(f"       pixels drawn {f2 >> 15}{'+' if f2 >> 15 == 0x1FFFF else ''}, most in one span {f2 & 0x1FF},"
              f" widest span as set up {f3 & 0xFFF}{'+' if f3 & 0xFFF == 0xFFF else ''} (over 256: x off the screen)")
    for s, x in enumerate((w[20], w[21], w[28], w[29])):
        print(f"       texture slot {s} (bank {slot[s]}): {x >> 16} blocks, longest wait {x & 0xFFFF} clk"
              f"{' (saturated)' if x & 0xFFFF == 0xFFFF else ''}")
    if v6:
        # nds_gpu3d g_dbg (0x0205): 22-bit counters from frame start to frame start, >> 6, saturating at 0xFFFF
        c = lambda x: f"{x * 64:,}{'+' if x == 0xFFFF else ''} clk ({x * 64 / 1120380 * 100:.0f} % of a DS frame)"
        print(f"       store fetcher waiting for the 3D ring's room (F_WAIT, fy > y_lim; g3dsmon wait-limit) {c(f3 >> 16)}")
        print(f"       store fetcher waiting for the loader (F_WAIT, fy <= y_lim; g3dsmon wait-loader) {c(f3 & 0xFFFF)}")
        print(f"       store loader waiting for its PSRAM grant (l_req, !l_ack; g3dsmon wait-grant) {c(w[30] >> 16)}")
        print(f"       3D ring's SDRAM write waiting for its grant (rg_wreq, !rg_wack) {c(w[30] & 0xFFFF)}")
    else:
        print(f"       palette: {w[30] >> 16} blocks, longest wait {w[30] & 0xFFFF} clk")
    # the checksum of a frame that read only end-of-line records (type 3: pf = 3) for its first n lines: a
    # rotate-xor of 3 per line (nds_gpu3d g_dbg cs_n); folded as dbg_f3d word 9
    def eol_only(n):
        c = 0
        for _ in range(n):
            c = ((c << 1 | c >> 31) & 0xFFFFFFFF) ^ 3
        return (c >> 16) ^ (c & 0xFFFF)
    nl = f0 >> 23 & 0xFF
    empty = nl and (w[31] & 0xFFFF) == eol_only(nl)
    if not v6:
        print(f"       store checksum lines 0-63 {w[31] >> 16:04x}, whole frame {w[31] & 0xFFFF:04x}"
              + (f" (= {nl} end-of-line records and nothing else: no polygon was read on lines 0-{nl - 1})" if empty else ""))
    if f0 >> 31 and nl:
        print(f"       {(f0 & 0x1FFFFF) / nl:,.0f} busy clk a line reached (the display takes 4,260 clk a line)")
    print(f"display: DS lines not drawn in time {w[25]}, most in one frame {w[26] >> 16}, last at line {w[26] & 0x1FF} of frame {w[27]}")
    secs = w[22]
    v5 = (w[1] >> 16) in (0x0204, 0x0205)  # RC10f: three words a second (+ 2D / 3D late lines), the last 32 seconds
    ns = 32 if v5 else 48
    n = min(secs, ns)
    print(f"history: {secs} seconds, the last {n} (swaps; restarted raster frames; the most raster clk in a frame, % of a"
          f" DS frame; the longest block wait, clk, and its kind; frames whose lines 0-63 checksum changed; the most"
          f" polygons; the widest span; the most pixels in a frame{'; 2D and 3D late lines' if v5 else ''}):")
    # (0x0205: B's width field is the most clocks a frame the fetcher waited for the ring's room, in 8,192s; no palette kind)
    print("      s  swaps  restart  raster%  wait  kind   chg  polys  " + ("ringW%" if v6 else "width") + "   pixels" + ("  late2D  late3D" if v5 else ""))
    kind = lambda k: f"slot{k}{slot[k]}" if k < 4 else "pal" if k == 4 else "?"
    for k in range(secs - n, secs):
        e = 32 + (3 if v5 else 2) * (k % ns)
        a = w[e]; b = w[e + 1]
        wt = a >> 3 & 0xFF
        c = f"  {w[e + 2] >> 16:6d}  {w[e + 2] & 0xFFFF:6d}" if v5 else ""
        # every per-second field saturates (core_top_ds g_log): a '+' marks a field at its ceiling
        sat = lambda x, m, t: f"{t}+" if x == m else f"{t}"
        print(f"  s{k:5d}  {sat(a >> 26, 63, a >> 26):>5}  {sat(a >> 20 & 0x3F, 63, a >> 20 & 0x3F):>7}"
              f"  {sat(a >> 11 & 0x1FF, 511, f'{(a >> 11 & 0x1FF) * 4096 / 1120380 * 100:.0f}'):>7}"
              f"  {'>16K' if wt == 255 else wt * 64:>5}  {kind(a & 7):6s} {'-' if v6 else sat(b >> 26, 63, b >> 26):>4}  {b >> 14 & 0xFFF:5d}"
              f"  {sat(b >> 6 & 0xFF, 255, f'{(b >> 6 & 0xFF) * 8192 / 1120380 * 100:.0f}' if v6 else (b >> 6 & 0xFF) * 16):>5}"
              f"  {'-' if v6 else sat(b & 0x3F, 63, (b & 0x3F) * 2048):>7}" + c)

def decode_v6(w):
    """the swap card (claude/rc11clog-phase, log 0x0206; core_top_ds g_log, nds_gpu3d g_dbg): the SWAP path and the raster
    per frame and per second, to tell lists merged from frames cut from the engine whole lists behind (plan-next 3b)"""
    print(f"APF:   ms since start-up {w[3]}, FIFO overflow {w[2] & 1}")
    print(f"DS:    running {w[14] & 1}, frames {w[9]}, retired ARM9 {w[10]} ARM7 {w[11]}, last PC ARM9 {w[12]:08x}")
    f0, f1, f3, f8 = w[16], w[17], w[19], w[30]
    f2, f9 = w[18], w[31]
    c = lambda x: f"{x * 64:,}{'+' if x == 0xFFFF else ''}"
    cls = ['<= 256', '257-512', '513-1024', '1025-2048', '2049-4094', '4095 (saturated)', '?', '?']
    nl = f0 >> 23 & 0xFF
    print(f"last raster frame: busy {f0 & 0x1FFFFF:,} clk ({(f0 & 0x1FFFFF) / 1120380 * 100:.0f} % of a DS frame),"
          f" {'RESTARTED (still busy at frame start)' if f0 >> 31 else 'finished'}, end-of-line records read {nl}"
          + (f" ({(f0 & 0x1FFFFF) / nl:,.0f} clk a line)" if nl else ""))
    print(f"       engine's polygons / vertices at the last engine swap {f1 & 0xFFF} / {f1 >> 16 & 0x1FFF}"
          + ("" if (w[1] >> 16) in (0x0207, 0x0208, 0x0209) else f"; polygons the store loaded this frame {f3 >> 8 & 0xFFF}{'+' if f3 >> 8 & 0xFFF == 0xFFF else ''}"))
    v7 = (w[1] >> 16) in (0x0207, 0x0208, 0x0209)  # the mix card (claude/rc11clog-mix): commands by class, the GX posters; no phases
    if not v7:
        print(f"       raster phases (clk, as +g3dperf): stream {c(f9 >> 16)}, edge {c(f2 >> 16)}, span + pixel {c(f2 & 0xFFFF)},"
              f" other {c(f9 & 0xFFFF)}; pixels {(f3 >> 4 & 15) * 8192}-{(f3 >> 4 & 15) * 8192 + 8191}"
              f"{'+' if f3 >> 4 & 15 == 15 else ''}, widest span {cls[f3 >> 1 & 7]}")
    else:
        names = ['BEGIN_VTXS', 'vertex', 'matrix', 'color/normal/texcoord/material/light', 'POLYGON_ATTR/TEXIMAGE/PLTT',
                 'BOX/POS/VEC_TEST', 'END/SWAP/VIEWPORT', 'NOP/unknown']
        mx = [w[20] & 0xFFFF, w[20] >> 16, w[21] & 0xFFFF, w[21] >> 16, w[28] & 0xFFFF, w[28] >> 16, w[29] & 0xFFFF, w[29] >> 16]
        print("       GX commands written this frame (command words; packed words decoded): " +
              ", ".join(f"{n} {x:,}{'+' if x == 0xFFFF else ''}" for n, x in zip(names, mx)) + f"; total {sum(mx):,}")
        who = lambda x: (f"DMA from {x & ~1:08x}" if x & 1 else f"ARM9 at PC {x & ~1:08x} (its last retired instruction)") if x else "none"
        print(f"       the last GX word posted: {who(w[23])}; the word that took a list past 32,767 entries: {who(w[24])}")
    sat3 = lambda x: f"{x}{'+' if x == 3 else ''}"
    print(f"       this frame: SWAP entries written {sat3(f1 >> 14 & 3)}, executed by the model {sat3(f1 >> 12 & 3)},"
          f" taken at a VBlank (sw_take) {sat3(f1 >> 30 & 3)}, engine swaps (swap_ack) {sat3(f0 >> 21 & 3)};"
          f" the most swaps owed {f3 >> 28}")
    print(f"       the drawn frame " + (f"ABANDONED at a swap after {f3 >> 20 & 0xFF} end-of-line records" if f1 >> 29 & 1 else "not abandoned")
          + f"; the most GX entries in one list {f8 >> 16:,}{'+' if f8 >> 16 == 0xFFFF else ''};"
          f" GX entries in use at the last engine swap {f8 & 0x1FFF:,}{'+' if f8 & 0x1FFF == 0x1FFF else ''}")
    if not v7:
        print(f"display: DS lines not drawn in time {w[25]}, most in one frame {w[26] >> 16}, last at line {w[26] & 0x1FF} of frame {w[27]}")
    else:
        fr = lambda x: f"frame {x - 1}" if x else "not yet"
        print(f"order of events (DS frame since reset, latched once): the first GX list past 20,000 entries {fr(w[25])},"
              f" the first raster restart {fr(w[26])}, the first GX spill full {fr(w[27])}")
        print(f"       GX writes held (FIFO / spill full) this frame {c(w[31] >> 16)} clk")
    secs = w[22]
    n = min(secs, 32)
    print(f"history: {secs} seconds, the last {n}: eng = engine swaps (so_done), rst = restarts, raster% = the most raster clk in"
          f" a frame, polys = the most at an engine swap; SWAP wr / ex / take / ack = entries written, executed by the model,"
          f" taken at a VBlank, engine swap_ack; " + ("held% = the clocks a GX write was held, % of the second" if v7 else "fs = raster frame starts") + "; owed = the most swaps owed; list = the most GX"
          f" entries in one list; late3D (in 4s):")
    print("      s  eng  rst  raster%  polys   wr   ex  take  ack" + (" held%" if v7 else "   fs") + "  owed    list  late3D")
    sat = lambda x, m: f"{x}+" if x == m else f"{x}"
    for k in range(secs - n, secs):
        e = 32 + 3 * (k % 32)
        a, b, cc = w[e], w[e + 1], w[e + 2]
        print(f"  s{k:5d}  {sat(a >> 26, 63):>3}  {sat(a >> 20 & 63, 63):>3}  {(a >> 11 & 0x1FF) * 4096 / 1120380 * 100:7.0f}"
              f"  {sat(a & 0x7FF, 0x7FF):>5}  {sat(b >> 26, 63):>3}  {sat(b >> 20 & 63, 63):>3}  {sat(b >> 14 & 63, 63):>4}"
              f"  {sat(b >> 8 & 63, 63):>3}  {(f"{(b & 0xFF) * 262144 / 67.03e6 * 100:4.0f}" + ("+" if b & 0xFF == 0xFF else " ")) if v7 else f"{sat(b >> 2 & 63, 63):>3}"}  {cc >> 28:>4}  {sat(cc >> 12 & 0xFFFF, 0xFFFF):>6}"
              f"  {(cc & 0xFFF) * 4:>6}")


def decode_wwatch(w):
    """log 0x0209 (the write-watch card, claude/rc11clog-wwatch f147219e9; nds_fabric dbg_mw, core_top_ds): every main-RAM
    write to the word 0x023106D4 (the golem's animation's frame-table address) at the fabric's main-RAM port, as
    log words 174-182: the count, then the first and the last write, each {0, kind 3, byte enables 4, 24'd1}, the data,
    {the ARM9's last retired PC (kinds 2, 3), the ARM7's (4), or the last DMA read address (0, 1, 5)}, the DS frame + 1.
    (This card has no RAM dump, Main RAM Timing, command mix, GX posters or order latches: those words read 0.)"""
    d = (w[174:183] + [0] * 9)[:9]
    kinds = ['ARM9 DMA', 'ARM7 DMA', 'ARM9 write', 'ARM9 line write (a D-cache write-back / eviction: the PC is not the'
             ' store\'s)', 'ARM7 write', 'posted DMA write (its CPU not kept)', 'sound / other', '?']
    print(f"write watch on main-RAM word 0x023106D4 (the animation's frame-table address): {d[0]} write(s)")
    for name, e in (('first', d[1:5]), ('last', d[5:9])):
        if not e[0] & 1:
            print(f"  {name}: none")
            continue
        k, be = e[0] >> 28 & 7, e[0] >> 24 & 15
        who = 'PC' if k in (2, 3, 4) else 'last DMA read address'
        print(f"  {name}: {kinds[k]}, byte enables {be:04b}, data {e[1]:08x}, {who} {e[2]:08x}, DS frame {e[3] - 1}")


def dump_json(w, path):
    """the 0x0208 RAM dump as tools/ds/golem_ramcmp.py's JSON card (alg rotx: the card's c = rotl32(c, 1) ^ word)"""
    import json
    d = (w[128:256] + [0] * 128)[:128]
    s16 = lambda x: x - 65536 if x >= 0x8000 else x
    js = {'alg': 'rotx', 'done': d[0] >> 16 & 1,
          'objects': [{'res': s16(x & 0xFFFF), 'frame': s16(x >> 16)} for x in d[1:25]],
          'blocks': d[25:38],
          'anim_head': b''.join(struct.pack('<I', x) for x in d[38:46]).hex(),
          'ftab': d[46:106], 'parts0': d[106:128]}
    open(path, 'w').write(json.dumps(js, indent=1))
    print(f"(the dump as golem_ramcmp.py JSON: {path})")


def decode_dump(w):
    """log 0x0208 (the RAM-dump card, claude/rc11clog-ramdump; nds_top nds_ramdump): words 128-255, read once from main RAM
    at the first GX list past 20,000 entries through the sound engine's fabric port"""
    d = (w[128:256] + [0] * 128)[:128]
    if d[0] >> 24 != 0xD8:
        print("RAM dump: none (word 128 is %08x: the trigger never came, or a log without the dump)" % d[0])
        return
    print(f"RAM dump at the first GX list past 20,000 entries: {'complete' if d[0] >> 16 & 1 else 'NOT complete'},"
          f" {d[0] & 0xFFFF} words written")
    print("  effect objects at 0x020E1B50 + 0x2A0 i: i: resource id (+104, halfword) / frame index (+116, halfword, signed)")
    for i in range(24):
        fi = d[1 + i] >> 16
        print(f"    {i:2d}: {d[1 + i] & 0xFFFF:04x} / {fi:5d}{' (negative: ' + str(fi - 65536) + ')' if fi >= 0x8000 else ''}", end='\n' if i % 4 == 3 else '')
    # c = 0; for each 32-bit little-endian word of the block in address order: c = rotl32(c, 1) ^ word
    print("  main RAM checksums, 64 KiB blocks from 0x02290000 (c = 0; per little-endian word in address order:"
          " c = rotl32(c, 1) ^ word):")
    print("    " + " ".join(f"{0x02290000 + (b << 16):08x}:{d[25 + b]:08x}" for b in range(13)))
    print("  animation at 0x023106D0, its first 8 words (+0 the frame count, +4 its frame table's address):")
    print("    " + " ".join(f"{x:08x}" for x in d[38:46]))
    ft = d[46:106]
    print(f"  its frame table (from {d[39]:08x}; 12 bytes a frame: +3 the part count, +8 the parts' address;"
          f" BAD0BAD0 = an address outside main RAM, not read):")
    for f in range(20):
        a, b, c = ft[3 * f:3 * f + 3]
        print(f"    frame {f:2d}: {a:08x} {b:08x} {c:08x}  parts {a >> 24:3d} at {c:08x}", end='\n' if f % 2 else ' |')
    print(f"  frame 0's parts (from {ft[2]:08x}; 16 bytes each):")
    for k in range(0, 22, 4):
        print("    " + " ".join(f"{x:08x}" for x in d[106 + k:106 + min(k + 4, 22)]))


if __name__ == '__main__':
    main()
