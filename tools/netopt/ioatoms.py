#!/usr/bin/env python3
"""ioatoms.py NETLIST.vo OUT.txt: every pin's I/O atoms as Quartus holds them after synthesis, read from the functional
netlist its simulation-netlist writer produces (quartus_eda), one line each: atom type, pin, parameters (open drain,
bus hold, ...), and for every input port whether it is a constant (and which) or a signal. That writer shows what the
VQM writer leaves out: an undriven pin appears as an open-drain buffer fed with 1, a pin driven high as a plain one.
run.sh takes this once after the RTL synthesis and once after the netlist's: the two files must be identical."""
import sys, re
t = open(sys.argv[1], errors='replace').read(); out = []
for m in re.finditer(r'^(cyclonev_io_[io]buf|cyclonev_pseudo_diff_out|cyclonev_ddio_out|cyclonev_ddio_in|cyclonev_ddio_oe|cyclonev_delay_chain|cyclonev_io_pad) (\S+) \((.*?)\);\n(.*?)\n\n', t, re.M | re.S):
    typ, name, ports, rest = m.groups()
    name = re.sub(r'(_I|~I)$', '', name)
    P = sorted((k, v if (v in ('vcc', 'gnd') or re.fullmatch(r"\d+'b[01]+", v)) else ('' if v == '' else 'signal')) for k, v in re.findall(r'\.(\w+)\(([^)]*)\)', ports))
    D = sorted(re.findall(r'defparam \S+ \.(\w+) = ([^;]+);', rest))
    out.append('%s %s | %s | %s' % (typ, name, ' '.join('%s=%s' % x for x in D), ' '.join('%s:%s' % x for x in P)))
assert out, 'no I/O atoms found'
open(sys.argv[2], 'w').write('\n'.join(sorted(out)) + '\n')
print('I/O atoms: %d (%d open-drain buffers)' % (len(out), sum(1 for l in out if 'open_drain_output="true"' in l)))
