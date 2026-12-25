#!/usr/bin/env python3
"""test_remap.py [NETWORKS]: remap.py's asknown() and same() against a full count. Small random networks (60), each with forms ABC makes of it and forms that split
cells into two halves behind an input and its inverse, which can lose a known value. For each form every mix of 0, 1 and unknown is counted through:
asknown() must say yes where no output is known less often, or with another value, and no everywhere else. Each form also goes to same() with one bit
of one cell's table inverted, and as it is: it must say yes where every output is right for all inputs, and no everywhere else. Needs both kinds of
answers to have come up in both."""
import sys, os, random, itertools, subprocess, tempfile, shutil
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from remap import ABC, RECIPES, asknown, libs, same, readblif, tidy, writeblif
rnd = random.Random(5)
def network(n, m, k):
    """n inputs, m cells of up to k inputs, each cell's table using all of them"""
    ins = ['n%d' % i for i in range(n)]; C = {}; nets = list(ins)
    for i in range(m):
        I = rnd.sample(nets[-8:], rnd.randint(2, k))
        while True:
            t = rnd.getrandbits(1 << len(I))
            if all(any((t >> j & 1) != (t >> (j ^ 1 << q) & 1) for j in range(1 << len(I))) for q in range(len(I))): break
        C['n%d' % (n + i)] = (I, t); nets.append('n%d' % (n + i))
    return ins, C
def can(C, val, x):
    """the values net x can have"""
    if x not in val:
        I, t = C[x]; v = [can(C, val, b) for b in I]
        val[x] = {t >> j & 1 for j in range(1 << len(I)) if all((j >> (len(I) - 1 - i) & 1) in v[i] for i in range(len(I)))}
    return val[x]
def halves(C, q):
    F = {}
    for x, (I, t) in C.items():
        if len(I) < 3 or rnd.random() > q: F[x] = (I, t); continue
        h = 1 << (len(I) - 1); lo = t & ((1 << h) - 1); F[x + 'p'] = (I, lo); F[x + 'q'] = (I, t ^ lo); F[x] = ([x + 'p', x + 'q'], 0b1110)
    return F
def bit(C):
    x = rnd.choice(sorted(C)); return {**C, x: (C[x][0], C[x][1] ^ 1 << rnd.randrange(1 << len(C[x][0])))}
def main(count):
    d = tempfile.mkdtemp(); libs(d); tab = {}; eq = {}
    try:
        for k in range(count):
            ins, C = network(7, 9, 4); used = {b for I, t in C.values() for b in I}; outs = [x for x in C if x not in used]; ins = [b for b in ins if b in used]; forms = []
            writeblif(d + '/t.blif', ins, outs, C, {b: 0 for b in ins}, {b: 20 for b in outs})
            for r in list(RECIPES)[:4]:
                subprocess.run([ABC, '-c', 'read_blif -n t.blif; %s; write_blif t.out' % RECIPES[r]], cwd=d, stdout=subprocess.DEVNULL, check=True); forms.append(tidy(readblif(d + '/t.out'), set(outs)))
            forms += [halves(C, .15), halves(C, .5)]; may = set(rnd.sample(ins, 3))
            for F, said in zip(forms, asknown(d + '/t', d, ins, outs, C, forms, may)):
                mixes = itertools.product(*[({0}, {1}, {0, 1}) if b in may else ({0}, {1}) for b in ins])
                keeps = all(can(F, dict(v), x) <= can(C, dict(v), x) for v in (dict(zip(ins, m)) for m in mixes) for x in outs)
                tab[keeps, said] = tab.get((keeps, said), 0) + 1
            forms = forms[:4] + [bit(F) for F in forms]
            for F, said in zip(forms, same(d + '/t', d, ins, outs, C, forms)):
                alike = all(can(F, dict(v), x) == can(C, dict(v), x) for v in (dict(zip(ins, m)) for m in itertools.product(({0}, {1}), repeat=len(ins))) for x in outs)
                eq[alike, said] = eq.get((alike, said), 0) + 1
    finally: shutil.rmtree(d)
    wrong = tab.get((True, False), 0) + tab.get((False, True), 0); both = tab.get((True, True), 0), tab.get((False, False), 0)
    bad = eq.get((True, False), 0) + eq.get((False, True), 0); two = eq.get((True, True), 0), eq.get((False, False), 0); ok = not wrong and not bad and all(both + two)
    print('%d forms keep what is known, %d lose it, asknown() wrong on %d; %d forms have the same function, %d another, same() wrong on %d  RESULT %s' % (both + (wrong,) + two + (bad, 'PASS' if ok else 'FAIL'))); return int(not ok)
if __name__ == '__main__': sys.exit(main(int(sys.argv[1]) if len(sys.argv) > 1 else 60))
