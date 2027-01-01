# NDS_MiSTer 1604cd0651's rule for the ARM7 in main RAM, against the DS's rows. cycles: first word 9 (data at 7), next 2; a run that began with word 7 of a block ends; 119 words
class M:
    def __init__(s, last=True, lim=119): s.t=0; s.free=0; s.one=False; s.n=0; s.last=last; s.lim=lim; s.brk=True
    def fetch(s, a, half=False):                     # a main RAM code fetch; returns when its data are used
        word = not (half and a & 2)
        first = s.brk or word and (s.last and s.one or s.n >= s.lim)
        if first: st = max(s.free, s.t - 1 if s.gap else s.t); s.free = st + (8 if half else 9); s.one = (a & 31) >> 2 == 7; s.n = 1; s.t = s.free - 2
        else:
            c = 1 if half else 2; s.free = max(s.free, s.t) + c; s.t = s.free - 2
            if word: s.one = False; s.n += 1
        s.brk = False; s.gap = False
    brk=False; gap=False
    def ins(s, pc, kind, half=False, tgt=None):      # kind: internal and WRAM/I/O data cycles behind the fetch; 'b' a taken branch
        w = 2 if half else 4
        s.fetch(pc + 2*w, half)
        if kind == 'b':
            s.brk = True; s.fetch(tgt, half); s.fetch(tgt + w, half)
        elif kind: s.t += kind; s.brk = True; s.gap = True
def loop(body, base, half=False, **k):              # body: [(pc offset, kind, target offset)] ; SUBS, BNE to the first
    w = 2 if half else 4; m = M(**k); r = []
    for n in range(24):
        for o, kd, tg in body: m.ins(base + o, kd, half, None if tg is None else base + tg)
        r.append(m.t)
    return (r[20] - r[8]) / 12
def straight(kd, base, half=False, **k):
    w = 2 if half else 4; b = [(i*w, kd, None) for i in range(64)] + [(64*w, 0, None), (65*w, 'b', 0)]
    return loop(b, base, half, **k) / 64
def bs(stride, base, half=False, **k):
    w = 2 if half else 4; b = [(i*stride, 'b', (i+1)*stride) for i in range(64)] + [(64*stride, 0, None), (64*stride+w, 'b', 0)]
    return loop(b, base, half, **k) / 64
def ring(n, stride, base, rounds=64, **k):
    b = [(i*stride, 'b', (i+1)*stride) for i in range(n)]
    return b
if __name__ == '__main__':
    B = 0x02300010
    ds = {'alu': (2.234375,2.234375,2.234375,2.34375), 4: (14.109375,14.109375,14.109375,14.21875), 16: (13.234375,13.234375,13.234375,16.84375), 32: (13.234375,13.234375,13.234375,20.34375)}
    for k, v in ds.items():
        for i, d in enumerate(v):
            f = (lambda **q: straight(0, B + 4*i, **q)) if k == 'alu' else (lambda **q: bs(k, B + 4*i, **q))
            print(f'{k!s:4} offset {4*i:2}  DS {d:9.6f}  rule {f():9.6f}  without the block end {f(last=False):9.6f}')
    for n, kd, d in (('shift by reg / LDR WRAM', 1, 9.23), ('LDR WRAM', 2, 9.22), ('STR WRAM', 1, 9.23), ('MUL rs32', 4, 10.23), ('MUL small', 1, 9.234), ('B', None, 14.10)):
        print(f'{n:24} DS {d}', [round(straight(kd, 0x02300000 + o) if kd else bs(4, 0x02300000 + o), 3) for o in range(0, 32, 4)])
