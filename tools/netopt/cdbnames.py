#!/usr/bin/env python3
"""cdbnames.py NETLIST.vqm OUT.pkl: read a netlist as quartus_cdb wrote it, every line of it.
quartus_cdb writes a name that needs no backslash without a space behind it: "cyclonev_lcell_comb netopt_w1_I(" and
"defparam netopt_w1_I.lut_mask = ...". vqm.py, and the tools that work on the text, know a cell by " (" and a setting by
" ." and skip any other line without a word: fit #4648 was stopped for three cells "missing after the read-back" that
were there. So the space goes in first, in place; a file without such names is not touched (the step store's key is a
hash of it). Then vqm.py reads the file, and every line outside a cell must be of a known kind and every cell, port,
setting and assignment in the text must be one that was read. Exit 1 with the first line that was not."""
import collections, os, pickle, re, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import vqm
fn, out = sys.argv[1:3]
KIND = r'(?:dffeas|cyclonev_\w+)'; NAME = r'[A-Za-z_][\w$]*'
src = open(fn, encoding='latin-1', newline='').read()
txt, nc = re.subn(r'^(%s %s)\($' % (KIND, NAME), r'\1 (', src, flags=re.M)
txt, ns = re.subn(r'^(defparam %s)\.(?=\w+ = )' % NAME, r'\1 .', txt, flags=re.M)
if txt != src:
    open(fn + '.new', 'w', encoding='latin-1', newline='').write(txt); os.replace(fn + '.new', fn)
cells, alias = vqm.parse(fn)
# the same text once more, line by line and with looser patterns than vqm.py's: is all of it in what vqm.py read?
got = collections.Counter(); bad = []; body = None
def nm(s): return s.strip().lstrip('\\').strip()
for i, l in enumerate(txt.split('\n'), 1):
    if ' renamed_net_' in l: l = l.replace('| renamed_net_', '|renamed_net_').replace('__ALT_INV__ renamed_net_', '__ALT_INV__renamed_net_')     # as vqm.py does
    if body is not None:                                     # inside a cell, or the module's list of pins
        m = re.match(r'\s*\.(\w+)\s*\(', l)
        if m and body:
            got['ports'] += 1
            if m.group(1) not in cells.get(body, {'ports': ()})['ports']: bad.append((i, l, 'a port that was not read'))
        if l.endswith(');'): body = None
        continue
    if not l.strip() or l.startswith('//'): continue
    w = re.match(r'\w*', l).group(0)
    if w == 'module': body = None if l.endswith(');') else ''
    elif re.match(KIND + r'\s', l):
        body = nm(re.sub(r'\s*\(\s*$', '', l.split(None, 1)[1])); got['cells'] += 1
        if body not in cells: bad.append((i, l, 'a cell that was not read'))
        if l.endswith(');'): body = None
    elif w == 'defparam':
        got['settings'] += 1; m = re.match(r'defparam\s+(.+?)\s*\.(\w+)\s*=', l)
        if not m or m.group(2) not in cells.get(nm(m.group(1)), {'params': ()})['params']: bad.append((i, l, 'a setting that was not read'))
    elif w == 'assign':
        got['assignments'] += 1; m = re.match(r'assign\s+(.+?)\s*=', l)
        if not m or nm(m.group(1)) not in alias: bad.append((i, l, 'an assignment that was not read'))
    elif w not in ('wire', 'input', 'output', 'inout', 'endmodule'): bad.append((i, l, 'a line of an unknown kind'))
have = {'cells': len(cells), 'ports': sum(len(c['ports']) for c in cells.values()), 'settings': sum(len(c['params']) for c in cells.values()), 'assignments': len(alias)}
for k, n in have.items():                                    # (two of one name would be one in what was read)
    if n != got[k]: bad.append((0, '', '%d %s in the text, %d read' % (got[k], k, n)))
print(', '.join('%d %s' % (n, k) for k, n in have.items()) + '; a space put behind the names of %d cells and %d settings' % (nc, ns))
for i, l, why in bad[:12]: print('NOT READ: line %d: %s%s' % (i, why, ': ' + l[:120] if l else ''))
print('%d lines not read  RESULT %s' % (len(bad), 'FAIL' if bad else 'PASS'))
if bad: sys.exit(1)
pickle.dump((cells, alias), open(out, 'wb'))
