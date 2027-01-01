#!/usr/bin/env python3
"""gen.py N SEED OUT [up] [red] [xyw]: random polygons for tb_gxclip.sv and what ucode.py's clip (CLIPQ, CLIPS) makes of them; red: red from (c << 12) | 0FFh (CLRF); up: texture coordinates rounded up (CLTU), exact but where
the unit's 31-bit fraction is not enough (counted: w differences past 2^15, one sub-step); xyw: a new vertex's X, Y and W as the DS rounds them (CLXY).
One case: a header (n cs box fara ocm), 8 groups x 9 words, then the result (none ovf n), its groups and words."""
import random, sys
PAST = [0, 0]
XYW, UP, RF = "xyw" in sys.argv[4:], "up" in sys.argv[4:], 0xFF if "red" in sys.argv[4:] else 0
M = 0xFFFFFFFF
def s32(v):
    v &= M
    return v - (1 << 32) if v >> 31 else v
def tr(p):                                 # trunc0(p / 2^31)
    return -((-p) >> 31) if p < 0 else p >> 31
def clip(rf, la, n, cs, ocm, fara, pool):
    """rf: group -> [x, y, z, w, r, g, b, s, t]; the list; (none, ovf, list, pool)"""
    rf = {g: list(w) for g, w in rf.items()}
    for g in la[:cs]:
        rf[g] = list(rf[g])                # (COPYV's copy: w 24 bits)
        rf[g][3] &= 0xFFFFFF
    lst, ovf, made = list(la[:n]), False, set()
    for c in (2, 1, 0):
        new = False
        for sg in (1, 0):
            if not ocm >> (c + (0 if sg else 3)) & 1:
                continue
            e = lambda g: s32(rf[g][3] - rf[g][c] if sg else rf[g][3] + rf[g][c])
            out = [(rf[g][3] < rf[g][c]) if sg else (rf[g][c] < -rf[g][3]) for g in lst]
            res = lst[:cs]
            k = len(lst)
            for i in range(cs, k):
                g = lst[i]
                if not out[i]:
                    res.append(g); continue
                if c == 2 and sg and not fara:
                    return True, ovf, lst[:cs], pool, rf, made
                for j in ((i - 1) % k, (i + 1) % k):
                    if out[j]:
                        continue
                    h = lst[j]
                    if pool == 32:
                        pool, ovf = 31, True
                    ng = pool; pool += 1; new = True
                    for v in (g, h):
                        rf[v][4] = s32(rf[v][4] & ~0xFFF | RF)
                    num, t = -e(g), e(h)
                    q = (num << 31) // (num + t) + 1
                    a, b = rf[h], rf[g]
                    if q >> 31:
                        w = list(a)
                    else:
                        w = [s32(b[m] + tr((a[m] - b[m]) * q)) for m in range(9)]
                    if UP:
                        for m in (7, 8):
                            x = b[m] - ((b[m] - a[m]) * num // (num + t)); p = (a[m] - b[m]) * q
                            w[m] = a[m] if q >> 31 else b[m] + (p >> 31) + int(bool(p & 0x7FFFFFFF) if p < 0 else bool(p & 0x7FFF0000))
                            PAST[0] += 1; PAST[1] += w[m] != x
                            assert abs(w[m] - x) <= (num + t >= 1 << 15)
                    if XYW and not q >> 31:
                        for m in range(4):
                            p = (a[m] - b[m]) * q; lo = p & 0x7FFFFFFF; hi = lo >> 16
                            if m >= 2: r = lo >> 30                                          # Z and W to the nearest
                            elif m == 1: r = int(p < 0 and hi == 0x7FFF)                     # Y down
                            elif p < 0: r = int(lo != 0)                                     # X up where it falls
                            else: r = int(hi != 0) if c == 2 else lo >> 30                   # ... and rises: near and far; top and bottom
                            w[m] = s32(b[m] + (p >> 31) + r)
                    w[c] = w[3] if sg else -w[3]
                    rf[ng] = w; made.add(ng); res.append(ng)
            lst = res
        if new:                            # CMASK
            for g in lst:
                for m in (4, 5, 6):
                    rf[g][m] = s32(rf[g][m] | 0xFFF)
    return not lst, ovf, lst, pool, rf, made
def main():
    n, seed, out = int(sys.argv[1]), int(sys.argv[2]), open(sys.argv[3], "w")
    R = random.Random(seed)
    h = lambda v: f"{v & M:08x}"
    st = {}
    for k in range(n):
        box = R.random() < 0.15
        cs = 0 if box else R.choice((0, 0, 2))
        ln = 4 if box else R.choice((3, 3, 4))
        mag = R.choice((0x1000, 0x8000, 0x40000, 0x400000))
        rf = {}
        for g in range(8):
            w = R.randint(1, mag) if R.random() < 0.85 else R.randint(-mag // 2, 0)
            if g < 2 and R.random() < 0.1 and mag > 0x40000:
                w = R.randint(1 << 24, (1 << 24) + mag)
            p = [R.randint(-2 * abs(w) - 4, 2 * abs(w) + 4) if R.random() < 0.4 else R.randint(-abs(w), abs(w)) for _ in range(3)]
            if R.random() < 0.15:
                p[R.randrange(3)] = R.choice((w, -w, w + 1, -w - 1))
            rf[g] = p + [w] + [(R.randrange(512) << 12) | 0xFFF for _ in range(3)] + [R.randint(-32768, 32767) for _ in range(2)]
        gs = R.sample(range(2, 8), 4)
        la = [0, 1] + gs[:2] if cs else gs
        fara = R.random() < 0.7
        if cs:                             # (a reused pair is a polygon's kept, inside one: its outcodes do not count)
            for g in (0, 1):
                rf[g][3] = abs(rf[g][3]) or 1
                wl = rf[g][3] & 0xFFFFFF
                for m in range(3):
                    rf[g][m] = max(-wl, min(wl, rf[g][m]))
        ocm = 0
        for g in la[cs:ln]:
            for c in range(3):
                ocm |= (rf[g][3] < rf[g][c]) << c | (rf[g][c] < -rf[g][3]) << (c + 3)
        if not ocm:
            continue
        none, ovf, lst, pool, r2, made = clip(rf, la, ln, cs, ocm, fara, 16 if box else 8)
        if len(lst) > 15:
            continue
        cut = len(made)
        st[cut] = st.get(cut, 0) + 1
        out.write(f"{ln:08x} {cs:08x} {int(box):08x} {int(fara):08x} {ocm:08x} " + " ".join(f"{g:08x}" for g in la) + "\n")
        for g in range(8):
            out.write(" ".join(h(v) for v in rf[g]) + "\n")
        out.write(f"{int(none):08x} {int(ovf):08x} {len(lst):08x} {min(pool, 31):08x}\n")
        if not none and not ovf:
            for g in lst:
                out.write(f"{g:08x} " + " ".join(h(v) for v in r2[g]) + "\n")
    if UP: print("texture coordinates", PAST[0], "not exact", PAST[1])
    print("new vertices: cases", dict(sorted(st.items())))
if __name__ == "__main__":
    main()
