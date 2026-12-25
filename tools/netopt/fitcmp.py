#!/usr/bin/env python3
"""fitcmp.py REF.fit.rpt NEW.fit.rpt [REF.sta.rpt NEW.sta.rpt [REF.fit.log NEW.fit.log]]: what a netlist-route fit (NEW) must share with a
normal fit of the same source and seed (REF): the pin tables (pincmp.py, run from here) and, read from the reports:
  must be the same   fitter settings, ignored assignments, I/O banks, every package pin, I/O assignment warnings,
                     I/O rules, PLL usage, global signals, device options, operating conditions, the totals of M10K,
                     MLAB bits, block bits, DSP blocks, PLLs and pins, and per RAM (by name): mode, clocking, depths,
                     widths, input registers, read-during-write modes, size, init file and whether it is built from
                     M10K or MLAB
  reported only      what the fitter decides for itself and what is a label: the RAM "Type" column (AUTO in a normal
                     build, the block type in a netlist build), which bit slices share an M10K, registers the fitter
                     packs into RAM, DSP or pins for timing, delay chains, placement
A RAM output-register column may differ only where the fitter's own table of netlist changes shows registers packed
into that RAM. Instance names are compared without array brackets.
The one known difference of kind: the source marks some registers as synchronizers (an HDL attribute, which a
netlist cannot carry); the route re-issues it as a project assignment, and the fitter lists that as ignored for a
netlist register. It is accepted only with the two timing reports given and their synchronizer summaries (chains
found, shortest chain, the statement on specified synchronizers) the same in every corner; the clocks and the
unconstrained ports must be the same too.
With the two fit logs: the fitter-only guides of the constraint files (their "N -> M" messages, read by quartus_fit)
must match in both. The counts include the fitter's duplicate registers, so they differ by a few; a guide that
matches nothing where the normal fit's matches something, or falls short by more than a quarter and more than 8,
is a difference (fit #4242: seven guides, RAM port registers under another name). This is a coarse check after
the fit; the exact one is the build's own constraints view (sdcview.py). Exit 1 on any difference in the first
group.
--other-card (anywhere on the line): REF is a normal fit of another source, the last card that fits without the
route. What follows from the source is then reported, not judged (the set of memories and their totals, DSP
blocks, the seed and other fitter settings, ignored assignments, synchronizer chains, guide counts); pins, I/O
banks and rules, package pins, PLLs, global signals, device options, clocks and unconstrained ports must still
be the same, and the memories both have must still be built the same way."""
import sys, re, collections
OTHER = '--other-card' in sys.argv
sys.argv = [a for a in sys.argv if a != '--other-card']
SOURCE = ('Fitter Settings', 'Ignored Assignments', 'Fitter DSP Block Usage Summary', 'total:', 'RAM: the same', 'timing analyzer: synchronizer', 'constraint')
def sections(path):
    L = open(path, errors='replace').read().split('\n'); out = collections.OrderedDict(); i = 0
    while i < len(L):
        if L[i].startswith('+--') and i + 2 < len(L) and L[i + 1].startswith('; ') and L[i + 1].rstrip().endswith(';') and L[i + 1].count(';') == 2 and L[i + 2].startswith('+--'):
            title = L[i + 1].strip('; ').strip(); j = i + 3; rows = []; hdr = None
            while j < len(L) and (L[j].startswith(';') or L[j].startswith('+')):
                if L[j].startswith(';'):
                    f = [x.strip() for x in L[j].split(';')[1:-1]]
                    if hdr is None: hdr = f
                    else: rows.append(f)
                j += 1
            out.setdefault(title, []).append((hdr, rows)); i = j
        else: i += 1
    return out
def norm(s):
    s = re.sub(r'\[(\d+)\]\.', r'_\1.', s); s = re.sub(r'(~I|_I)\b', '', s)
    return s.replace('~q', '')
A = sections(sys.argv[1]); B = sections(sys.argv[2]); bad = 0
STA = None
if len(sys.argv) > 4:
    def sta(path):
        t = open(path, errors='replace').read(); S = sections(path)
        meta = []; settle = []; L = t.split('\n')
        for i, l in enumerate(L):
            m = re.match(r'; (\S[^;]*Model) Metastability Summary ;$', l)
            if m:
                j = i + 2; body = []
                while j < len(L) and L[j].strip(): body.append(L[j]); j += 1
                settle.append((m.group(1), ' '.join(x.split(':')[-1].strip() for x in body if 'Settling Time' in x)))
                meta.append((m.group(1), '\n'.join(x for x in body if 'Settling Time' not in x)))       # the settling time follows the placement
        clocks = sorted(tuple(r[:8]) for h, rows in S.get('Clocks', [])[:1] for r in rows)
        unc = [tuple(r) for h, rows in S.get('Unconstrained Paths Summary', [])[:1] for r in rows]
        return meta, clocks, unc, settle
    STA = (sta(sys.argv[3]), sta(sys.argv[4]))
def say(ok, what, detail=''):
    global bad
    src = OTHER and not ok and what.startswith(SOURCE)            # follows from the source: another card
    if not ok and not src: bad += 1
    print('%-9s %s%s' % ('same' if ok else 'note' if src else 'DIFFERS', what, ('  ' + detail) if detail else ''))
import subprocess, os
r = subprocess.run([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), 'pincmp.py'), sys.argv[1], sys.argv[2]], capture_output=True, text=True)
for l in r.stdout.strip().split('\n')[:-1][:8]: print('             ' + l[:200])
say(r.returncode == 0, 'pin tables (pincmp.py): ' + (r.stdout.strip().split('\n') or ['no output'])[-1])
SAME = ('Fitter Settings', 'Ignored Assignments', 'Incremental Compilation Partition Settings', 'I/O Bank Usage', 'All Package Pins', 'Optimized GXB Elements',
        'I/O Assignment Warnings', 'PLL Usage Summary', 'Global & Other Fast Signals', 'Fitter DSP Block Usage Summary', 'I/O Rules Summary', 'I/O Rules Details',
        'I/O Rules Matrix', 'Fitter Device Options', 'Operating Settings and Conditions')
DROP = {'Location', 'Fan-Out', 'Global Resource Used', 'Global Line Name', 'Location assigned by', 'Enable Signal Source Name'}
for t in SAME:
    if t not in A and t not in B: continue
    if t not in A or t not in B: say(False, t, 'in one report only'); continue
    for k, (ha, ra) in enumerate(A[t]):
        hb, rb = B[t][k] if k < len(B[t]) else (None, [])
        if ha != hb: say(False, t, 'columns differ'); continue
        keep = [i for i, h in enumerate(ha or ()) if h not in DROP]
        ca = collections.Counter(tuple(norm(r[i]) for i in keep if i < len(r)) for r in ra)
        cb = collections.Counter(tuple(norm(r[i]) for i in keep if i < len(r)) for r in rb)
        oa = list((ca - cb).elements()); ob = list((cb - ca).elements())
        if t == 'Ignored Assignments' and not oa and ob and all(r[0] == 'Synchronizer Identification' for r in ob) and STA and STA[0][0] and STA[0][0] == STA[1][0]:
            print('%-9s %s: %d synchronizer markings of the source are listed as ignored in NEW (a netlist register does not take them); the timing '
                  'analyzer\'s synchronizer summaries are the same in both: %s' % ('note', t, len(ob), '; '.join(sorted(set(' '.join(x.split()) for m in STA[0][0] for x in m[1].split('\n') if x.strip())))[:230]))
            continue
        say(not oa and not ob, '%s (%d rows)' % (t, len(ra)), '' if not oa and not ob else '%d rows only in REF, %d only in NEW' % (len(oa), len(ob)))
        for r in oa[:4]: print('             REF: ' + ' | '.join(x for x in r if x)[:200])
        for r in ob[:4]: print('             NEW: ' + ' | '.join(x for x in r if x)[:200])
# totals
def total(S, name):
    for h, rows in S.get('Fitter Resource Usage Summary', []):
        for r in rows:
            if r and r[0].lstrip('- ').startswith(name): return r[1]
    return None
for nm in ('M10K blocks', 'Total MLAB memory bits', 'Total block memory bits', 'Total DSP Blocks', 'Fractional PLLs', 'I/O pins', 'Global signals', 'DLLs', 'JTAGs'):
    a, b = total(A, nm), total(B, nm)
    if a is None and b is None: continue
    say(a == b, 'total: ' + nm, '%s / %s' % (a, b))
# RAM by name
ha, ra = A['Fitter RAM Summary'][0]; hb, rb = B['Fitter RAM Summary'][0]
da = {norm(r[0]): r for r in ra}; db = {norm(r[0]): r for r in rb}
say(set(da) == set(db), 'RAM: the same %d memories by name' % len(da), '' if set(da) == set(db) else 'only in one: %s' % sorted(set(da) ^ set(db))[:2])
MUST = ('Mode', 'Clock Mode', 'Port A Depth', 'Port A Width', 'Port B Depth', 'Port B Width', 'Port A Input Registers', 'Port B Input Registers', 'Size',
        'Implementation Port A Depth', 'Implementation Port A Width', 'Implementation Port B Depth', 'Implementation Port B Width', 'Implementation Bits',
        'Mixed Width RDW Mode', 'Port A RDW Mode', 'Port B RDW Mode', 'ECC Mode', 'ECC Pipeline Registers')
col = {h: i for i, h in enumerate(ha)}; diff = collections.Counter(); info = collections.Counter(); ex = {}
def packed(S, ram):
    base = norm(ram).rsplit('|', 1)[0]; n = 0
    for h, rows in S.get('Fitter Netlist Optimizations', []):
        for r in rows:
            if len(r) > 6 and r[1] == 'Packed Register' and norm(r[6]).startswith(base): n += 1
    return n
for n in da:
    if n not in db: continue
    x, y = da[n], db[n]
    for h in MUST:
        if x[col[h]] != y[col[h]]: diff[h] += 1; ex.setdefault(h, (n, x[col[h]], y[col[h]]))
    if x[col['MIF']].rsplit('/', 1)[-1] != y[col['MIF']].rsplit('/', 1)[-1]: diff['MIF'] += 1; ex.setdefault('MIF', (n, x[col['MIF']], y[col['MIF']]))
    if (x[col['M10K blocks']] != '0', x[col['MLABs']] != '0') != (y[col['M10K blocks']] != '0', y[col['MLABs']] != '0'): diff['built from M10K or MLAB'] += 1; ex.setdefault('built from M10K or MLAB', (n, '', ''))
    for h in ('Port A Output Registers', 'Port B Output Registers'):
        if x[col[h]] != y[col[h]]:
            S, r = (B, y) if y[col[h]] == 'yes' else (A, x)
            k = packed(S, r[0])
            if k: info['%s: registers packed by the fitter (%d)' % (h, k)] += 1
            else: diff[h + ' (no packed registers reported)'] += 1; ex.setdefault(h + ' (no packed registers reported)', (n, x[col[h]], y[col[h]]))
    for h in ('Type', 'M10K blocks', 'Fits in MLABs'):
        if x[col[h]] != y[col[h]]: info[h + (': %s -> %s' % (x[col[h]], y[col[h]]) if h == 'Type' else '')] += 1
say(not diff, 'RAM: mode, clocking, sizes, input registers, read-during-write, init file, M10K or MLAB', ', '.join('%s in %d (%s: %s / %s)' % (h, k, ex[h][0][-50:], ex[h][1], ex[h][2]) for h, k in diff.items()))
for h, k in sorted(info.items()): print('%-9s RAM: %s in %d memories' % ('note', h, k))
if STA:
    say(STA[0][0] == STA[1][0] and bool(STA[0][0]), 'timing analyzer: synchronizer summary in every corner (%d corners)' % len(STA[0][0]))
    print('%-9s timing analyzer: worst available settling time per corner %s / %s' % ('note', ', '.join(x[1] for x in STA[0][3]), ', '.join(x[1] for x in STA[1][3])))
    say(STA[0][1] == STA[1][1] and bool(STA[0][1]), 'timing analyzer: clocks (%d)' % len(STA[0][1]))
    pa_ = [r for r in STA[0][2] if 'Paths' not in r[0]]; pb_ = [r for r in STA[1][2] if 'Paths' not in r[0]]
    say(pa_ == pb_ and bool(pa_), 'timing analyzer: illegal and unconstrained clocks and ports', '' if pa_ == pb_ else '%s / %s' % (pa_, pb_))
    for x, y in zip(STA[0][2], STA[1][2]):
        if 'Paths' in x[0] and x != y: print('%-9s timing analyzer: %s %s / %s (path counts follow the netlist)' % ('note', x[0], '/'.join(x[1:]), '/'.join(y[1:])))
# for information
def res(S, name):
    for h, rows in S.get('Fitter Resource Usage Summary', []):
        for r in rows:
            if r and r[0].startswith(name): return r[1].split('/')[0].strip()
print('%-9s ALMs needed %s / %s; LABs %s / %s' % ('note', res(A, 'ALMs needed'), res(B, 'ALMs needed'), res(A, 'Total LABs'), res(B, 'Total LABs')))
for t in ('Fitter Netlist Optimizations',):
    ca = collections.Counter((r[1], r[3]) for h, rows in A.get(t, []) for r in rows if len(r) > 3)
    cb = collections.Counter((r[1], r[3]) for h, rows in B.get(t, []) for r in rows if len(r) > 3)
    for k in sorted(set(ca) | set(cb)):
        if ca[k] != cb[k]: print('%-9s fitter netlist changes, %s (%s): %d / %d' % ('note', k[0], k[1], ca[k], cb[k]))
if len(sys.argv) > 6:
    def guides(f):
        d = collections.defaultdict(lambda: [0, 0])
        for l in open(f, errors='replace'):
            m = re.match(r'\s*Info: (.*?):? (\d+) -> (\d+)', l)
            if m: d[m.group(1).strip()] = [max(d[m.group(1).strip()][0], int(m.group(2))), max(d[m.group(1).strip()][1], int(m.group(3)))]
        return d
    ga, gb = guides(sys.argv[5]), guides(sys.argv[6]); ng = 0
    for k in sorted(set(ga) | set(gb)):
        (fa, ta), (fb, tb) = ga.get(k, [0, 0]), gb.get(k, [0, 0])
        if not (fa and ta): continue                            # matches nothing in the normal fit either
        if not (fb and tb) or fa - fb > max(8, 0.25 * fa) or ta - tb > max(8, 0.25 * ta):
            print('%-9s constraint guide "%s": %d -> %d in the normal fit, %d -> %d here' % ('note' if OTHER else 'DIFFERS', k, fa, ta, fb, tb)); ng += 1
    print('%-9s constraint messages with counts: %d in the normal fit, %d here; %d guides match clearly less' % ('same' if not ng else 'note' if OTHER else 'DIFFERS', len(ga), len(gb), ng))
    if not OTHER: bad += ng
print('RESULT %s' % ('PASS: nothing differs that the fitter does not decide for itself' if not bad else 'FAIL: %d differences' % bad))
sys.exit(1 if bad else 0)
