#!/usr/bin/env python3
"""graft.py OLD.pkl NEW.pkl BASE.pkl BASE.vqm OUT.vqm LIST.txt HOT.txt: the short route. A small change of the RTL goes onto a netlist an
earlier build has finished, in place of the hour the steps take on the whole design.

OLD is the synthesis of the RTL the finished netlist BASE was made from, NEW that of the new RTL, both without the registers that are 0 from
power-up on. Every input of a register, memory, DSP block and pin is compared between OLD and NEW as a function of what the registers, memories,
DSP blocks and pins put out. Where it is the same, BASE's logic stays. Where it differs, BASE gets NEW's logic, copied cell for cell by
restore.py down to nets BASE has just as NEW does. A register only NEW has is added, one only OLD has is removed. LIST.txt gets the inputs.
Of registers that always hold the same value quartus_map keeps one, and not the same one in every run. Such a register has another name in
NEW, nothing else (samename()): OLD and BASE get NEW's names first. LIST.names gets them, for graftchk.py.

It gives up, and the build then takes the long route, when
  - more than NETOPT_GRAFT_MAX (300) inputs differ: the steps would save room there, and late paths would get no care
  - a memory, DSP block, pin or clock differs, or a register's clock, clear or power-up value
  - a changed input at one of the fast clocks lies deeper than deep.py allows, or it gets later than it was in BASE and has less than
    NETOPT_GRAFT_ROOM (1.0) ns to spare by the list of paths that were short of time in placed fits (HOT.txt): such an input needs the steps
Nothing here is trusted: graftchk.py compares the result with both RTLs, and all checks behind it run as in every build."""
import sys, os, re, pickle, collections, time, random
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, LC, OUTS, CONST, emit, em
from vqm import CELL, parse
from wholeeq import same_cells, CONTROLS
from graftchk import Shared, inputs, lit, twin, unread, load, opened, rename
from xrob import Side
from late import Late, SETUP
from sooner import Smooth, hot, ends, NEVER
import deep, restore
MAX, ROOM, DEEP = int(os.environ.get('NETOPT_GRAFT_MAX', '300')), float(os.environ.get('NETOPT_GRAFT_ROOM', '1.0')), float(os.environ.get('NETOPT_DEEP', '1.5'))
NAMES = {'outclk_wire[0]': 'clk_bus', 'outclk_wire[1]': 'clk_mem', 'outclk_wire[5]': 'clk_sys', 'outclk_wire[7]': 'clk_2x', 'outclk_wire[8]': 'clk_sys_e'}
FAST = ('clk_mem', 'clk_sys', 'clk_2x', 'clk_sys_e'); PERIOD = {'clk_bus': 29.8, 'clk_mem': 9.9, 'clk_sys': 14.9, 'clk_2x': 7.5, 'clk_sys_e': 14.9, 'clk_74a': 13.5}
def stop(msg): raise SystemExit('graft.py: ' + msg + '. The short route does not take this change: build it without the seed letter b')
def clockname(ck):
    b = ck[0].rsplit('|', 1)[-1]; return NAMES.get(b, b.split('~')[0]) + ('~' if ck[1] else '')
def addregs(fin, fout, cells):
    """registers added to the text of a netlist"""
    out = []; wires = there = False
    for l in open(fin, errors='replace').read().split('\n'):
        if not there and CELL.match(l):
            for n in sorted(cells):
                c = cells[n]; out.append('dffeas ' + em(n) + '(\n' + ',\n'.join('\t.' + p + '(' + em(ss[0]) + ')' for p, ss in c['ports'].items()) + ');')
                out += ['defparam ' + em(n) + '.' + k + ' = "' + v + '";' for k, v in c['params'].items()] + ['']
            there = True
        out.append(l)
        if l == 'wire gnd;' and not wires: out += ['wire ' + em(c['ports']['q'][0]) + ';' for n, c in sorted(cells.items())]; wires = True
    if not (wires and there): raise SystemExit('graft.py: no place for the new registers in ' + fin)
    open(fout, 'w').write('\n'.join(out))
def differ(O, W):
    """the inputs of NEW that OLD has too, with another function: [(cell, port, index)]"""
    S = Shared(); LO = S.lits(O); LW = S.lits(W, LO); out = []
    for n, p, i in inputs(W):
        if n not in O.cells: continue
        a, b = lit(LO, n, p, i), lit(LW, n, p, i)
        if a is None or b is None: stop('%s has other pins than in the finished netlist\'s RTL' % n)
        if not S.equal(a, b): out.append((n, p, i))
    pads = [a for a, (b, i) in W.alias.items() if '__ALT_INV__' not in a]
    odd = [a for a in pads if not S.equal(LO.of(O.alias[a][0]), LW.of(W.alias[a][0]))]
    return out, odd, S.asked
def samename(O, W, gone, added):
    """registers of OLD that NEW has under another name: {cell: (its name in NEW, its output, that one's name in NEW)}. A pair has the same clock, clear,
    power-up value and next state once each reads itself under the new name; pairs already found count for the next ones"""
    isreg = lambda c: c['type'] == 'dffeas'; left = [n for n in gone if isreg(O.cells[n])]; free = [n for n in added if isreg(W.cells[n])]; names = {}
    if not left or not free or len(left) * len(free) > 2500: return names
    S = Shared(); LO, LW = S.lits(O), S.lits(W); A = S.A; m = {}; q = lambda N, n: N.cells[n]['ports']['q'][0]
    def put(f):
        """f of OLD with the registers of M under their new names"""
        memo = {}; st = [f >> 1]
        while st:
            y = st[-1]
            if y in memo: st.pop(); continue
            if A.n[y] is None: memo[y] = m.get(y, 2 * y); st.pop(); continue
            ch = [z >> 1 for z in A.n[y] if z >> 1 not in memo]
            if ch: st += ch; continue
            a, b = A.n[y]; memo[y] = A.AND(memo[a >> 1] ^ (a & 1), memo[b >> 1] ^ (b & 1)); st.pop()
        return memo[f >> 1] ^ (f & 1)
    def word(f):
        """f under 1,024 random values of its variables"""
        memo = {}; st = [f >> 1]; one = (1 << 1024) - 1; v = lambda z: memo[z >> 1] ^ (one if z & 1 else 0)
        while st:
            y = st[-1]
            if y in memo: st.pop(); continue
            if A.n[y] is None: memo[y] = random.Random(y).getrandbits(1024) if y else 0; st.pop(); continue
            ch = [z >> 1 for z in A.n[y] if z >> 1 not in memo]
            if ch: st += ch; continue
            memo[y] = v(A.n[y][0]) & v(A.n[y][1]); st.pop()
        return v(f)
    def pins(N, n):
        P = N.cells[n]['ports']; return ['next'] + sorted(p for p in P if p != 'q' and not (p in CONTROLS and not (p == 'asdata' and 'aload' in P)))
    more = True
    while more:
        more = False
        for a in list(free):
            for g in left:
                if O.cells[g]['params'] != W.cells[a]['params'] or pins(O, g) != pins(W, a): continue
                m[A.var(q(O, g)) >> 1] = A.var(q(W, a)); f = [(put(lit(LO, g, p, 0)), lit(LW, a, p, 0)) for p in pins(W, a)]
                if all(x == y or word(x) == word(y) for x, y in f) and all(S.equal(x, y) for x, y in f):
                    names[g] = (a, q(O, g), q(W, a)); left.remove(g); free.remove(a); more = True; break
                del m[A.var(q(O, g)) >> 1]
    return names
def times(N, hotfile, cells):
    """{cell: (clock, estimate of its latest input, room by HOT or None)}"""
    START, CK, LIMIT = hot(hotfile); L = Smooth(N, START, Smooth.COLD); by = collections.defaultdict(dict); out = {}; todo = []
    for name, ck, nets, n in ends(L):
        if name in LIMIT and '~' not in name: by[ck][name] = LIMIT[name][0]
        if n in cells: todo.append((name, ck, nets, n))
    low = {ck: sorted(v.values())[len(v) // 20] for ck, v in by.items() if len(v) >= 20}
    for name, ck, nets, n in todo:
        t = max([L.of(b) + v + (0.0 if d and b in N.drv and len(N.rd.get(b, ())) == 1 else L.wire(b)) for b, v, d in nets], default=0.0)
        q = N.cells[n]['ports']['q'][0] if N.cells[n]['type'] == 'dffeas' else name; lim = LIMIT.get(q, LIMIT.get(name, (low.get(ck),)))[0]
        room = None if lim is None or t < -NEVER / 2 else lim - t
        if n not in out or (room is not None and (out[n][2] is None or room < out[n][2])): out[n] = (clockname(ck), t, room)
    return out
def main(argv):
    old, new, base, basev, outv, lst, hotf = argv[1:8]; t0 = time.time(); O, W, B = load(old), load(new), load(base); tmp = outv + '.0'
    isreg = lambda c: c['type'] == 'dffeas'; only = lambda: ([n for n, c in W.cells.items() if c['type'] != LC and n not in O.cells], [n for n, c in O.cells.items() if c['type'] != LC and n not in W.cells])
    added, gone = only(); names = samename(O, W, gone, added)
    with open(os.path.splitext(lst)[0] + '.names', 'w') as f: f.writelines('\t'.join((g,) + v) + '\n' for g, v in names.items())
    if names:                                                                    # the finished netlist takes the new names, its file too
        cells, alias = rename(*pickle.load(open(base, 'rb'))[:2], names); pickle.dump((cells, alias), open(tmp + 'n.pkl', 'wb')); O = NL(rename(O.cells, O.alias, names))
        t = {'\\' + k: '\\' + v for g, (a, x, y) in names.items() for k, v in ((g, a), (x, y))}
        with open(tmp + 'n.vqm', 'w') as f: f.write(re.sub(r'\\\S+', lambda w: t.get(w.group(0), w.group(0)), open(basev, errors='replace').read()))
        base, basev = tmp + 'n.pkl', tmp + 'n.vqm'; B = load(base); added, gone = only()
        print('%d registers of the finished netlist have another name in this synthesis, nothing else: %s' % (len(names), ', '.join('%s now %s' % (x.rsplit('|', 1)[-1], y.rsplit('|', 1)[-1]) for a, x, y in names.values())))
    odd = [n for n in added if not isreg(W.cells[n])] + [n for n in gone if not isreg(O.cells[n])]
    odd += [n for n, c in W.cells.items() if c['type'] != LC and n in O.cells and not twin(O, W, n)]
    odd += sorted({x[0] for x in opened(O) ^ opened(W)} - set(odd))
    if odd: stop('%d cells that are neither logic nor a plain register differ (%s)' % (len(odd), ', '.join(sorted(odd)[:3])))
    pads = lambda N: {a: i for a, (b, i) in N.alias.items() if '__ALT_INV__' not in a}
    if pads(O) != pads(W): stop('the pins\' names differ')
    changed, pins, asked = differ(O, W)
    print('compared with the finished netlist\'s RTL: %d inputs with another function, %d registers new, %d gone; %d questions to ABC; %.0fs' % (len(changed), len(added), len(gone), asked, time.time() - t0)); sys.stdout.flush()
    if pins: stop('%d pins with other logic (%s)' % (len(pins), ', '.join(pins[:3])))
    # registers the changed logic reads and the finished netlist no longer has (nothing read them): they come back
    need = list(added); have = set(added); SW = Side(new); todo = collections.OrderedDict(((n, p if p != 'next' else 'd', i), 'changed') for n, p, i in changed)
    def reads(n, ports):
        for p in ports:
            for s in W.cells[n]['ports'].get(p, ()):
                for b in SW.cone(s)[1]:
                    e = SW.drvany.get(b)
                    if e is not None and isreg(W.cells[e[0]]) and e[0] not in B.cells and e[0] not in have: have.add(e[0]); need.append(e[0])
    for (n, p, i) in list(todo): reads(n, ('d',) + tuple(CONTROLS) if isreg(W.cells[n]) else (p,))
    for n in need: reads(n, ('d',) + tuple(CONTROLS))                              # (need grows while it is read)
    for n in need: todo[(n, 'd', 0)] = 'new' if n in added else 'back'
    todo = collections.OrderedDict((k, v) for k, v in todo.items() if k[0] in B.cells or k[0] in have)      # a register nothing reads, that the finished netlist left out
    if len(todo) > MAX: stop('%d inputs differ from the finished netlist\'s RTL, more than %d' % (len(todo), MAX))
    # the new registers go into the netlist first, with nothing at their data inputs yet
    SB = Side(base); regs = {}
    for n in need:
        P = W.cells[n]['ports']; Q = {}
        for p, ss in P.items():
            if p in CONTROLS: continue
            b, inv = W.res(ss[0]) if p != 'q' else (ss[0], False)
            if p != 'q' and b not in CONST and (inv and b not in B.inv_alias or SB.cone(b)[0] != SW.cone(b)[0]): stop('the clock or clear of %s is logic the finished netlist does not have' % n)
            Q[p] = [B.inv_alias[b] if inv and b not in CONST else ('gnd' if CONST[b] == inv else 'vcc') if b in CONST else b]
        Q['d'] = ['gnd']; regs[n] = {'type': 'dffeas', 'ports': {p: Q[p] for p in ('clk', 'd', 'clrn', 'aload', 'prn', 'q') if p in Q}, 'params': dict(W.cells[n]['params'])}
    addregs(basev, tmp + '.vqm', regs); cells, alias = pickle.load(open(base, 'rb'))[:2]; clash = [n for n in regs if n in cells]
    if clash: raise SystemExit('graft.py: the finished netlist has %s already' % clash[0])
    cells.update(regs); pickle.dump((cells, alias), open(tmp + '.pkl', 'wb'))
    with open(lst, 'w') as f: f.writelines('%s\t%s\t%d\t%s\n' % (n, p, i, v) for (n, p, i), v in todo.items())
    use = outv + '.in'
    skip = os.environ.get('NETOPT_GRAFT_SKIP')                                      # a planted bug (test_graft.py): this input keeps its old logic
    with open(use, 'w') as f: f.writelines('%s\t%s\t%d\n' % k for k in todo if '%s %s[%d]' % k != skip)
    if todo: restore.main(['restore.py', new, tmp + '.pkl', tmp + '.vqm', use, tmp + '2.vqm'], copy_all=True)
    else: os.replace(tmp + '.vqm', tmp + '2.vqm')
    # registers the new RTL no longer has: what still reads one does not depend on it (graftchk.py proves that)
    drop = [n for n in gone if n in B.cells]
    c, al = parse(tmp + '2.vqm'); pickle.dump((c, al), open(tmp + '2.pkl', 'wb')); N = NL((c, al))
    if drop:
        for n in drop:
            q = N.cells[n]['ports']['q'][0]
            for rc, rp, ri in list(N.rd.get(q, ())): N.setin(rc, rp, ri, 'vcc' if N.res(N.cells[rc]['ports'][rp][ri])[1] else 'gnd', False)
            if q in N.asink: stop('a pin reads %s, which the new RTL no longer has' % n)
            for p, ss in N.cells[n]['ports'].items():
                if p != 'q':
                    for i, x in enumerate(ss): N.rd[N.res(x)[0]].discard((n, p, i))
            del N.cells[n]
        N.final_sweep(); print(emit(N, tmp + '2.pkl', tmp + '2.vqm', outv)); c, al = parse(outv); N = NL((c, al))
    else: os.replace(tmp + '2.vqm', outv)
    for f in (tmp + '.vqm', tmp + '.pkl', tmp + '2.vqm', tmp + '2.pkl', tmp + 'n.vqm', tmp + 'n.pkl', use):
        if os.path.exists(f): os.remove(f)
    # the list, with each input's clock and time
    ours = {n for n, p, i in todo}; at = times(N, hotf, ours); before = times(B, hotf, ours & set(B.cells)); A, D = deep.ends(Late(W)), deep.ends(Late(N)); top = collections.defaultdict(float); short = []; reg = {}; dreg = {}; breg = {}
    for (n, p, i), (t, ck) in deep.ends(Late(B)).items():                       # the same in the base, for the list
        if n in ours: breg[(n, 'd' if isreg(B.cells[n]) else p, i)] = t
    for (n, p, i), (t, ck) in A.items():
        top[ck] = max(top[ck], t)
        if isreg(W.cells[n]): reg[n] = t
    for (n, p, i), (t, ck) in D.items():
        if isreg(N.cells[n]): dreg[n] = (t, ck)
    rows = collections.OrderedDict(); full = []
    for (n, p, i), v in todo.items():
        ck, t, room = at.get(n, ('no clock', 0.0, None)); r = isreg(W.cells[n]); d = dreg.get(n) if r else D.get((n, p, i)); was = reg.get(n) if r else A.get((n, p, i), (None,))[0]; why = ''
        if ck.rstrip('~') in FAST:
            if room is not None and room < min(ROOM, (before[n][2] if before.get(n, (0, 0, None))[2] is not None else 99) - .2): why = 'LESS THAN %.1f ns TO SPARE' % ROOM
            if d is not None and d[0] > max((was or 0.0) + 2 * DEEP, .6 * top[d[1]]): why = 'TOO DEEP'
        if why: short.append(n)
        if t < -NEVER / 2: t = d[0] if d is not None else 0.0          # a clock HOT does not name: late.py's plain estimate
        old = before.get(n, (0, breg.get((n, p, i), breg.get((n, 'd', 0)))))[1]; old = breg.get((n, p, i)) if old is None or old < -NEVER / 2 else old
        full.append((n, p, i, v, ck, t, room)); k = (ck, v, re.sub(r'\[\d+\]', '[*]', re.sub(r'~I$', '', n.replace('core_top:ic|', ''))) + ('' if r else ' ' + p))
        x = rows.setdefault(k, [0, t, room, set(), 0.0]); x[0] += 1; x[1] = max(x[1], t); x[4] = max(x[4], old or 0.0); x[2] = room if x[2] is None else x[2] if room is None else min(x[2], room); x[3] |= {why} - {''}
    for (ck, v, name), (m, t, room, why, old) in sorted(rows.items()):  # by clock and bus: how many, the latest one's time, the latest before, the least room
        print('  %-9s %-7s %3d  about %4.1f ns (%s) of %4s, room %s  %s%s' % (ck, v, m, t, 'was %4.1f' % old if v == 'changed' else ' not there', PERIOD.get(ck.rstrip('~'), '?'), '%5.1f' % room if room is not None else '    -', name, '  ' + ', '.join(sorted(why)) if why else ''))
    with open(lst, 'w') as f: f.writelines('%s\t%s\t%d\t%s\t%s\t%.1f\t%s\n' % (x[:6] + ('-' if x[6] is None else '%.1f' % x[6],)) for x in full)
    if short: stop('%d changed inputs at a fast clock have too little time' % len(set(short)))
    by = collections.Counter(at.get(n, ('no clock',))[0] for n, p, i in todo)
    print('graft: %d inputs get the new RTL\'s logic (%s), %d registers new, %d back, %d gone; logic cells %d -> %d; %.0fs' % (
        len(todo), ', '.join('%d %s' % (k, c) for c, k in by.most_common()) or 'none', len(added), len(need) - len(added), len(drop), len(B.lc), len(N.lc), time.time() - t0))
if __name__ == '__main__': main(sys.argv)
