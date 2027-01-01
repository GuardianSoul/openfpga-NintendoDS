# a scene's ARM7 code in main RAM: cycles a frame by the DS's rule (model.py), with A7_CL bit 64 and without it (bench rows)
#   main_rule_cost.py TRACE_DIR FRAMES NAME   (census --trace-dir --trace-op 1)
import numpy as np, sys
from main_rule import M
d = sys.argv[1]; FR = float(sys.argv[2])
w = np.fromfile(d+'/arm7.trc', dtype=np.uint32).reshape(-1, 17); pc = w[:,0]; th = (w[:,1]>>5)&1; op = np.fromfile(d+'/arm7.op', dtype=np.uint32)
ix = np.nonzero((pc>>24)==2)[0]
def run(last=True):
    m = M(last=last); tot = off = b64 = 0; ls = []; prev = None; det = dict(br=0, brh=0, mem=0, slow=0, seq=0, seqh=0, n7=0, thumb=0)
    for i in ix:
        i = int(i); a = int(pc[i]); h = bool(th[i]); o = int(op[i]); wd = 2 if h else 4; det['thumb'] += h
        nxt = int(pc[i+1]) if i+1 < len(pc) else a+wd; taken = nxt != a+wd
        if h: o &= 0xffff; me = o>>11 == 9 or o>>12 in (5,6,7,8,9,12) or o&0xF600 == 0xB400; sl = o&0xFFC0 in (0x4080,0x40C0,0x4100,0x41C0,0x4340); ld = bool(o>>11&1)
        else: me = o>>26&3 == 1 or o>>25&7 == 4 or (o>>25&7 == 0 and o&0x90 == 0x90 and o&0x60) or o&0x0FB00FF0 == 0x01000090; sl = o>>26&3 == 0 and not o>>25&1 and o>>4&1 and not me; ld = bool(o>>20&1)
        nr = bin(o & (0xff if h else 0xffff)).count('1') if (h and o>>12 == 12 or h and o&0xF600 == 0xB400 or not h and o>>25&7 == 4) else 1
        t0 = m.t
        if prev != i-1: m.brk = True; m.gap = False; m.fetch(a, h); m.fetch(a+wd, h)
        kd = (nr + ld) if me else 1 if sl else 0
        if taken and nxt>>24 == 2: m.ins(a, 'b', h, nxt)
        else: m.ins(a, kd, h)
        tot += m.t - t0
        l = (a+2*wd)>>5; held = l in ls
        if l in ls: ls.remove(l)
        ls = [l]+ls[:1]
        if taken and nxt>>24 == 2:
            tl = nxt>>5; th_ = tl in ls; off += 3 if th_ else 12.2; b64 += 13; det['brh' if th_ else 'br'] += 1; det['n7'] += (nxt&31)>>2 == 7
            if tl in ls: ls.remove(tl)
            ls = [tl]+ls[:1]
        elif me: off += (6.1 if ld else 4.1)+nr-1; b64 += 9.4+nr-1; det['mem'] += 1
        elif sl: off += 3.2; b64 += 9.3; det['slow'] += 1
        else: c = 1 if held or h else 2; off += c; b64 += c; det['seqh' if held else 'seq'] += 1
        prev = i
    return tot/FR, off/FR, b64/FR, {k: round(v/FR) for k, v in det.items()}
t, o, b, det = run(); t2 = run(False)[0]
print(sys.argv[3], 'main ins/frame', round(len(ix)/FR), 'DS rule %.0f (without the block end %.0f)  off %.0f  bit64 %.0f'%(t, t2, o, b), 'added %% of a frame: DS %.2f, bit64 %.2f'%((t-o)/5601.9, (b-o)/5601.9), det)
