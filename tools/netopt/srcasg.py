#!/usr/bin/env python3
"""srcasg.py MAP_RTL.rpt NETLIST.pkl RENAMES.txt: the assignments the normal flow takes from the HDL source and that
matter after synthesis (register preservation, no merging, synchronizer marking) as QSF lines by full node name, for a
project whose only source is the netlist. Names that are not registers of the netlist are listed as comments."""
import sys, pickle, re
KEEP = {'PRESERVE_REGISTER': 'ON', 'DONT_MERGE_REGISTER': 'ON', 'SYNCHRONIZER_IDENTIFICATION': None}
L = open(sys.argv[1], errors='replace').read().split('\n')
cells = pickle.load(open(sys.argv[2], 'rb'))[0]
ren = dict(l.split() for l in open(sys.argv[3])) if len(sys.argv) > 3 else {}
regs = set()
for n, c in cells.items():
    if c['type'] == 'dffeas': regs.add(c['ports']['q'][0])
def g(t):
    k = t.rfind('|'); return (t[:k].replace('[', '_').replace(']', '') + t[k:]) if k > 0 else t
i = 0; out = []; miss = 0
while i < len(L):
    if L[i].startswith('; Source assignments for'):
        ent = L[i][len('; Source assignments for'):].strip(' ;'); j = i + 4
        while j < len(L) and L[j].startswith(';'):
            f = [x.strip() for x in L[j].split(';')[1:-1]]; j += 1
            if len(f) < 4 or f[0] not in KEEP or f[3] == '-': continue
            if f[1].upper() == 'OFF': continue
            name = (ent + '|' + f[3]) if ent and ent != 'Top-level Entity: |apf_top' else f[3]
            name = re.sub(r'^Top-level Entity: \|[^|]*\|?', '', name)
            if name in regs: out.append('set_instance_assignment -name %s %s -to "%s"' % (f[0], KEEP[f[0]] or f[1], ren.get(name, g(name))))
            else: out.append('# not a register of the netlist: %s %s' % (f[0], name)); miss += 1
        i = j
    else: i += 1
print('\n'.join(sorted(set(out))))
sys.stderr.write('source assignments re-issued: %d, names not found: %d\n' % (len(set(out)) - len(set(o for o in out if o.startswith('#'))), len(set(o for o in out if o.startswith('#')))))
