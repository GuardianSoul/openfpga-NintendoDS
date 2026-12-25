#!/usr/bin/env python3
"""What the timing constraints see, for comparing the RTL synthesis with the netlist's.

sdcview.py view STA.log NAMES.txt RENAMES.txt OUT [COLLS.txt [EXC.txt]]
    one sorted line per keeper the timing analysis has in its post-map netlist (registers, RAM and DSP registers,
    ports: NAMES.txt, written by the Tcl in run.sh) and per message of reading the SDC files (the constraint files'
    own counts, ignored filters and ignored constraints: STA.log). Generate-array instance names are written the way
    the netlist has them (gen[N].inst -> gen_N.inst, as project.py rewrites them in the SDC).
sdcview.py cmp RTL.view NET.view RTL.pkl BACK.pkl
    the messages must be the same, no keeper may exist only in the netlist's view (but the enable nodes of a DSP
    atom's unused clocks), and a keeper only in the RTL's view must be a register of the RTL synthesis's netlist
    (RTL.pkl) that the netlist quartus_map now holds no longer has (BACK.pkl, the read-back: rtcheck.py has
    accounted for each). Then every name filter of every constraint, in the timing analysis and in the fitter,
    matches the same objects in both. Exit 1 otherwise.
    With COLLS.txt given to both views (one line per collection whose size a constraint file asked for, its objects
    by name, in the order asked), a message may differ in its counts where the collections behind those counts
    differ only by registers the netlist no longer has: each collection of the netlist's view must be the RTL
    view's without such registers, and every differing count must be the size of such a collection.
    With EXC.txt given to both views (every constraint that relaxes or cuts paths with the objects it names, and
    every clock with its source, as the Tcl in run.sh logs them), the two must have the same constraints in the same
    order with the same options, each naming the same objects but for registers the netlist no longer has, and the
    same clocks on the same sources (the clocks in any order)."""
import sys, re, pickle
def pairs(renames):
    ps = set()
    for l in open(renames):
        if not l.strip(): continue
        old = l.split()[0]
        for m in re.finditer(r'([A-Za-z_][A-Za-z0-9_]*)\[\d+\]\.(?=([A-Za-z_][A-Za-z0-9_]*))', old[:old.rfind('|') + 1] if '|' in old else ''):
            ps.add((m.group(1), m.group(2)))
    return sorted(ps)
def view(log, names, renames, out, colls=None, exc=None):
    ps = set(pairs(renames))
    frag = re.compile(r'\b([A-Za-z_][A-Za-z0-9_]*)\\?\[([0-9*]+)\\?\]\.(?=([A-Za-z_][A-Za-z0-9_]*))')
    def fix(t): return frag.sub(lambda m: '%s_%s.' % (m.group(1), m.group(2)) if (m.group(1), m.group(3)) in ps else m.group(0), t)
    res = []
    for l in open(names, errors='replace'):
        l = l.strip()
        if l: res.append('keeper ' + fix(l))
    for l in open(log, errors='replace'):
        l = l.rstrip('\n')
        if re.match(r'(Info: |Info \(332000\)|(Critical )?Warning \(332\d+\)|Error)', l) and not re.match(r'Info: (Command|Processing|Elapsed|Peak|Total CPU|Version|Copyright|\*+)', l):
            res.append('sdc ' + fix(re.sub(r'\s+File: .*$', '', l)))
    if colls:
        for i, l in enumerate(open(colls, errors='replace')):
            res.append('coll %06d %s' % (i, '\t'.join(sorted(fix(x) for x in l.rstrip('\n').split('\t') if x))))
    if exc:
        for i, l in enumerate(open(exc, errors='replace')):
            f = l.rstrip('\n').split('\t')
            if f[0] == 'ARG': f = f[:3] + sorted(fix(x) for x in f[3:] if x)
            elif f[0] == 'CLOCK': f = f[:3] + sorted(fix(x) for x in f[3:] if x)
            res.append('exc %06d %s' % (i, '\t'.join(f)))
    open(out, 'w').write('\n'.join(sorted(res)) + '\n')
    print('constraints view: %d keepers, %d messages' % (sum(1 for x in res if x.startswith('keeper ')), sum(1 for x in res if x.startswith('sdc '))))
def g(t):
    k = t.rfind('|'); return (t[:k].replace('[', '_').replace(']', '') + t[k:]) if k > 0 else t
def regs(pkl): return {g(c['ports']['q'][0]) for c in pickle.load(open(pkl, 'rb'))[0].values() if c['type'] == 'dffeas'}
def cmp(a, b, rtl, back):
    A = open(a).read().split('\n'); B = open(b).read().split('\n')
    ka = {x[7:] for x in A if x.startswith('keeper ')}; kb = {x[7:] for x in B if x.startswith('keeper ')}
    ma = [x for x in A if x.startswith('sdc ')]; mb = [x for x in B if x.startswith('sdc ')]
    bad = 0
    ra = regs(rtl); rb = regs(back); dropped = {x for x in ka - kb if x in ra and x not in rb}
    ca = [set(x[12:].split('\t')) - {''} for x in A if x.startswith('coll ')]; cb = [set(x[12:].split('\t')) - {''} for x in B if x.startswith('coll ')]
    shrunk = {}                      # (size in the RTL view, size in the netlist's) of the collections that lost dropped registers only
    if len(ca) != len(cb): print('  DIFFERS: %d collections asked for after the RTL synthesis, %d after the netlist synthesis' % (len(ca), len(cb))); bad += 1
    else:
        for i, (x, y) in enumerate(zip(ca, cb)):
            if x == y: continue
            if y - x or not (x - y) <= dropped:
                print('  DIFFERS: collection %d: %d objects only after the RTL synthesis that are not dropped registers, %d only after the netlist synthesis' % (i, len((x - y) - dropped), len(y - x))); bad += 1
            else:
                shrunk[(len(x), len(y))] = sorted(x - y)
    num = re.compile(r'\d+')
    if ma != mb:
        sa, sb = sorted(set(ma) - set(mb)), sorted(set(mb) - set(ma)); okc = 0
        if len(sa) == len(sb) and len(ma) == len(mb) and all(num.sub('#', x) == num.sub('#', y) for x, y in zip(sa, sb)):
            for x, y in zip(sa, sb):
                d = [(int(p), int(q)) for p, q in zip(num.findall(x), num.findall(y)) if p != q]
                if d and all(pq in shrunk for pq in d):
                    okc += 1
                    print('  counts differ by registers the netlist no longer has: %s  /  %s  (%s)' % (x[4:160], y[4:160], ', '.join(sorted(set(n for pq in d for n in shrunk[pq]))[:6])))
        if okc != len(sa) or not sa:
            for x in sa[:20]: print('  DIFFERS: only after the RTL synthesis:', x[4:260]); bad += 1
            for x in sb[:20]: print('  DIFFERS: only after the netlist synthesis:', x[4:260]); bad += 1
            bad = max(bad, 1)
        else: ma = mb = [m for m in ma if m in set(mb)] + ['(%d with counts explained)' % okc]
    # the constraints that relax or cut paths, and the clocks: the same lines, an object list at most shorter by
    # registers the netlist no longer has
    # (all_clocks lists the clocks in no fixed order: #4284 had two of the PLL's outputs the other way round. The clock
    # lines, which name each clock with its period and source, are compared sorted)
    xa = [x[11:].split('\t') for x in A if x.startswith('exc ')]; xb = [x[11:].split('\t') for x in B if x.startswith('exc ')]; nexc = 0
    xa, xb = [[l for l in v if l[0] != 'CLOCK'] + sorted(l for l in v if l[0] == 'CLOCK') for v in (xa, xb)]
    if len(xa) != len(xb): print('  DIFFERS: %d constraint and clock lines after the RTL synthesis, %d after the netlist synthesis' % (len(xa), len(xb))); bad += 1
    else:
        for i, (x, y) in enumerate(zip(xa, xb)):
            gone_objs = set(x[3:]) - set(y[3:])
            if x == y or (x[0] == 'ARG' and x[:3] == y[:3] and not set(y[3:]) - set(x[3:]) and all(o.split(':', 1)[-1] in dropped for o in gone_objs)):
                nexc += 1; continue
            print('  DIFFERS: constraint line %d: %s / %s' % (i, ' '.join(x)[:150], ' '.join(y)[:150])); bad += 1
    # a DSP atom's unused clock enables: unconnected after the RTL synthesis, tied off in a netlist that was read
    # (rtcheck.py), where the timing analyzer then shows a node for each (ENA_DFF1, ENA_DFF2). Nothing reaches them.
    dsp = {x for x in kb - ka if re.search(r'\|ENA_DFF[12]$', x) and re.sub(r'[12]$', '0', x) in ka}
    for x in sorted(kb - ka - dsp)[:20]: print('  DIFFERS: keeper only in the netlist:', x[:200])
    bad += len(kb - ka - dsp)
    gone = sorted(ka - kb); unexplained = [x for x in gone if not (x in ra and x not in rb)]
    for x in unexplained[:20]: print('  DIFFERS: keeper only in the RTL synthesis and not a register the netlist dropped:', x[:200])
    bad += len(unexplained)
    print('constraints view: %d registers and ports under the same names in both, %d only in the RTL synthesis (registers the netlist no longer has), '
          '%d enable nodes of unused DSP clocks only in the netlist, %d messages the same, %d constraint and clock lines naming the same objects; '
          '%d differences  RESULT %s'
          % (len(ka & kb), len(gone) - len(unexplained), len(dsp), len(ma) if ma == mb else 0, nexc, bad, 'PASS' if not bad else 'FAIL'))
    return 1 if bad else 0
if __name__ == '__main__':
    if sys.argv[1] == 'view': view(*sys.argv[2:8])
    elif sys.argv[1] == 'cmp': sys.exit(cmp(*sys.argv[2:6]))
    else: sys.exit(__doc__)
