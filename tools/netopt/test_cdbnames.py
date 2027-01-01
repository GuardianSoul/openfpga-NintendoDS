#!/usr/bin/env python3
"""test_cdbnames.py PROVEN.pkl BACK.vqm DIR: cdbnames.py in front of rtcheck.py. BACK.vqm is the read-back of PROVEN as
quartus_cdb wrote it, with at least one logic cell of a plain name (fit #4648 has three). As written it must pass, and
with vqm.py alone it must fail, as that fit did. Each planted bug must be caught: four wrong netlists by rtcheck.py, and
five texts that vqm.py would read only in part by cdbnames.py. Two minutes."""
import os, re, subprocess, sys
T = os.path.dirname(os.path.abspath(__file__)); proven, back, d = sys.argv[1:4]
src = open(back, encoding='latin-1', newline='').read()
c = next(m for m in re.finditer(r'^cyclonev_lcell_comb (\w+)\(\n((?:\t\..*\n)+)(?:defparam \1\..*\n)+', src, re.M) if m.group(2).count('.data') > 1)
cell, name = c.group(0), c.group(1); net = re.search(r'\.combout\((\w+)', cell).group(1)
pins = re.findall(r'\t\.data\w\((.*)\),\n', cell)
other = re.search(r'^cyclonev_lcell_comb \\\S+ \(\n(?:\t\..*\n)+(?:defparam .*\n)+', src, re.M).group(0)      # and one with a backslash
def put(old, new):
    assert src.count(old) == 1 and old != new, old[:80]
    return src.replace(old, new)
inv = lambda m: m.group(1) + ''.join('%X' % (15 - int(x, 16)) for x in m.group(2)) + '"'
cases = [('as written', src, None),
  ('one input reads another net', put(cell, cell.replace('(' + pins[-1] + ')', '(' + pins[0] + ')')), 'rtcheck'),
  ('the cell inverted', put(cell, re.sub(r'(lut_mask = ")(\w+)"', inv, cell)), 'rtcheck'),
  ('the cell gone', put(cell, ''), 'rtcheck'),
  ('a cell too many', put(cell, cell + re.sub(r'\b%s\b' % name, name + 'x', re.sub(r'\b%s\b' % net, net + 'x', cell))), 'rtcheck'),
  ('a header in another form', put(other, other.replace(' (\n', '\t(\n', 1)), 'cdbnames'),
  ('a port in another form', put(other, re.sub(r'\.(\w+)\(', r'.\1 (', other, count=1)), 'cdbnames'),
  ('a setting in another form', put(other, other.replace(' = ', '=', 1)), 'cdbnames'),
  ('two cells of one name', put(other, other + other), 'cdbnames'),
  ('a cell of an unknown kind', put(cell, cell + 'other_lcell_comb x (\n\t.combout(y));\n'), 'cdbnames')]
def run(tool, *a):
    r = subprocess.run([sys.executable, '-W', 'ignore', os.path.join(T, tool), *a], capture_output=True, text=True)
    l = (r.stdout + r.stderr).strip().split('\n'); return r.returncode, l
f, p = os.path.join(d, 'tcn.vqm'), os.path.join(d, 'tcn.pkl'); bad = 0
print('the plain cell: %s, %d inputs; the other: %s' % (name, len(pins), other.split()[1]))
for what, text, by in cases:
    open(f, 'w', encoding='latin-1', newline='').write(text)
    if by is None:                                           # the fault itself: the reader without cdbnames.py
        run('vqm.py', f, p); rc, l = run('rtcheck.py', proven, p); ok = rc == 1; bad += not ok
        print('%-30s %s  %s' % ('vqm.py alone', 'fails, as it should' if ok else 'PASSES', l[-1][:90]))
    rc, l = run('cdbnames.py', f, p); at = 'cdbnames'
    if rc == 0: rc, l = run('rtcheck.py', proven, p); at = 'rtcheck'
    ok = rc == 0 if by is None else rc == 1 and at == by
    bad += not ok; why = [x for x in l if x.startswith('NOT READ') or 'missing' in x or 'differs' in x or 'only in' in x]
    print('%-30s %s  %s' % (what, ('passes' if by is None else 'caught by ' + at + '.py') if ok else 'WRONG (rc %d at %s)' % (rc, at), (why or l[-1:])[0].strip()[:110]))
    sys.stdout.flush()
for x in (f, p):
    if os.path.exists(x): os.remove(x)
print('%d cases not as they should be  RESULT %s' % (bad, 'FAIL' if bad else 'PASS')); sys.exit(1 if bad else 0)
