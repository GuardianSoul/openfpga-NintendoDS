#!/usr/bin/env python3
"""test_rtcheck.py PROVEN.pkl BACK.pkl CELL READER: planted faults round an adder cell that came back as a plain one (rtcheck.py,
asplain; #4683). CELL and READER are the ends of the two cells' names; the pair of files must pass as it is. Each fault must fail.
test_rtcheck.py PROVEN.pkl BACK.pkl const TABLE: the same for a table without inputs, the constant 1 at registers' clock enables, that is
gone after the read-back (#4711), and for enables and other tables in general"""
import sys, os, pickle, copy, subprocess, tempfile
T = os.path.dirname(os.path.abspath(__file__)); pa, pb, cell, rd = sys.argv[1:5]
def run(a, b):
    r = subprocess.run([sys.executable, T + '/rtcheck.py', a, b], capture_output=True, text=True)
    return r.returncode, [l.strip()[:150] for l in r.stdout.split('\n') if 'DIFFERS' in l][:3], r.stderr[-300:]
r = run(pa, pb); print('as it is:', r); assert r[0] == 0
def cells(d): return d['cells'] if isinstance(d, dict) else d[0]
def find(d, e): m = [n for n in cells(d) if (n == e or n.endswith(('|' + e, e + '_I', e + '_I_I')) if '~GND' in e else n.endswith((e, e + '_I', e + '_I_I')))]; assert len(m) == 1, (e, m); return cells(d)[m[0]]
def inv(m): return '%0*X' % (len(m), int(m, 16) ^ ((1 << 4 * len(m)) - 1))
def f1(a, b): c = find(b, cell); c['params']['lut_mask'] = inv(c['params']['lut_mask'])                    # the plain output inverted
def f2(a, b): c = find(b, cell); p = c['ports']['datad'][0]; c['ports']['datad'] = [p.replace('[0]', '[1]')]    # another net at its input
def f3(a, b): c = find(b, rd); c['params']['lut_mask'] = inv(c['params']['lut_mask'])                      # its reader inverted
def f4(a, b): c = find(a, rd); c['ports']['datab'] = [find(a, cell)['ports']['cout'][0]]                   # the carry is read
def f5(a, b): c = find(a, cell); c['ports']['cin'] = ["1'b1"]                                              # another sum in the proven netlist
def regs(a, b, t):      # the registers the table enables: in the proven netlist, in the read-back
    net = find(a, t)['ports']['combout'][0]; A = cells(a); B = cells(b); m = [n for n in A if A[n]['type'] == 'dffeas' and A[n]['ports'].get('ena') == [net]]; assert m
    return [(A[n], B[n.replace('[', '_').replace(']', '') if n not in B else n]) for n in m]
def gated(a, b):        # a register with a real enable on both sides, one in the middle of the list
    A = cells(a); B = cells(b); m = sorted(n for n in A if A[n]['type'] == 'dffeas' and 'ena' in A[n]['ports'] and n in B and 'ena' in B[n]['ports']); n = m[len(m) // 2]; return A[n], B[n]
def g1(a, b): find(a, rd)['params']['lut_mask'] = '0' * 16                                                 # the constant is 0: its registers never load
def g2(a, b):                                                                                               # no constant: 0 for one value of a net
    c = find(a, rd); c['ports']['dataa'] = [regs(a, b, rd)[0][0]['ports']['d'][0]]; c['params']['lut_mask'] = 'D' * 16
def g3(a, b): regs(a, b, rd)[0][0]['ports']['ena'] = gated(a, b)[0]['ports']['ena']                         # one of its registers has a real enable in the proven netlist
def g4(a, b): regs(a, b, rd)[0][1]['ports']['ena'] = gated(a, b)[1]['ports']['ena']                         # ... in the read-back alone
def g5(a, b): gated(a, b)[1]['ports'].pop('ena')                                                            # another register has lost its enable in the read-back
def g6(a, b): r = regs(a, b, rd)[0]; r[0]['ports']['d'] = [find(a, rd)['ports']['combout'][0]]; r[1]['ports'].pop('d')     # the constant 1 was data, and the data is gone
def g7(a, b):                                                                                               # a table with inputs is missing
    A = cells(a); B = cells(b); m = sorted(n for n in A if A[n]['type'] == 'cyclonev_lcell_comb' and 'dataf' in A[n]['ports'] and n in B); B.pop(m[len(m) // 2])
def g8(a, b): find(b, '~GND~I')['params']['lut_mask'] = 'F' * 16                                            # the other constant, there on both sides, is 1 in the read-back
bad = 0
F = (f1, f2, f3, f4, f5)
if cell == 'const': F = (g1, g2, g3, g4, g5, g6, g7, g8)
for f in F:
    a = pickle.load(open(pa, 'rb')); b = pickle.load(open(pb, 'rb')); f(a, b)
    with tempfile.TemporaryDirectory() as t:
        pickle.dump(a, open(t + '/a', 'wb')); pickle.dump(b, open(t + '/b', 'wb')); r = run(t + '/a', t + '/b')
    ok = r[0] == 1 and r[1]; bad += not ok; print(f.__name__, 'caught' if ok else 'MISSED', r)
print('RESULT', 'FAIL' if bad else 'PASS'); sys.exit(bool(bad))
