#!/usr/bin/env python3
"""project.py TOP MAP_RTL.rpt NETLIST.pkl RENAMES.txt: turn the Quartus project in the current directory, which has just
been synthesized from RTL, into one whose source is TOP.vqm (the proven netlist) plus the design's own PLL modules:
  - the QSF's HDL source lines go, except the three PLL files; VQM_FILE comes in, and netopt_hiz.v (written here):
    the module vqmfix.py instantiates on every pin the design leaves undriven
  - names of generate-array instances lose their index brackets in the netlist (vqmfix.py), so the same instance
    names in the QSF and in the SDC files are rewritten the same way
  - the source-level assignments that still matter after synthesis are re-issued by name (srcasg.py)
The originals are kept as *.rtl."""
import sys, re, os, subprocess, shutil
top, maprpt, pkl, renames = sys.argv[1:5]
here = os.path.dirname(os.path.abspath(__file__))
qsf = open(top + '.qsf').read().split('\n')
PLL = ('nds_pll_ds.sv', 'mf_audio_pll.v', 'mf_audio_pll_0002.v')
keep = []; pll = {}; sdc = []
for l in qsf:
    m = re.match(r'\s*set_global_assignment\s+-name\s+(VERILOG_FILE|SYSTEMVERILOG_FILE|VHDL_FILE|QIP_FILE|VQM_FILE)\s+"?([^"\s]+)"?', l)
    if m:
        b = os.path.basename(m.group(2))
        if b in PLL and b not in pll: pll[b] = l
        continue
    m = re.match(r'\s*set_global_assignment\s+-name\s+SDC_FILE\s+"?([^"\s]+)"?', l)
    if m: sdc.append(m.group(1))
    keep.append(l)
assert set(pll) == set(PLL), 'the PLL sources are not in the project: %s' % sorted(set(PLL) - set(pll))
# instance-array fragments the netlist renamed: gen[N].inst -> gen_N.inst
pairs = set()
for l in open(renames):
    old = l.split()[0]
    # (the instance after the index is only looked at, not consumed: g_pair[0].g_lane[0].u_low holds two fragments)
    for m in re.finditer(r'([A-Za-z_][A-Za-z0-9_]*)\[\d+\]\.(?=([A-Za-z_][A-Za-z0-9_]*))', old[:old.rfind('|') + 1] if '|' in old else ''):
        pairs.add((m.group(1), m.group(2)))
# one pass over the text, each "gen[N]." judged by the instance that follows it (looked at, not consumed), so that a
# chain like g_pair[0].g_lane[0].u_low is rewritten whole
FRAG = re.compile(r'\b([A-Za-z_][A-Za-z0-9_]*)\\?\[([0-9*]+)\\?\]\.(?=([A-Za-z_][A-Za-z0-9_]*))')
def fix(text):
    n = [0]
    def f(m):
        if (m.group(1), m.group(3)) not in pairs: return m.group(0)
        n[0] += 1; return '%s_%s.' % (m.group(1), m.group(2))
    return FRAG.sub(f, text), n[0]
body, nq = fix('\n'.join(keep))
asg = subprocess.run([sys.executable, os.path.join(here, 'srcasg.py'), maprpt, pkl, renames], capture_output=True, text=True, check=True)
shutil.copy(top + '.qsf', top + '.qsf.rtl')
open('netopt_hiz.v', 'w').write("// tools/netopt: a pin the design leaves undriven, as the RTL has it (a 1'bz assignment below the top level)\n"
                                "module netopt_hiz (output wire o);\n    assign o = 1'bz;\nendmodule\n")
open(top + '.qsf', 'w').write(body.rstrip('\n') + '\n# netlist route (tools/netopt): the proven netlist, the PLLs from RTL, the undriven-pin module\n'
    + 'set_global_assignment -name VQM_FILE %s.vqm\n' % top + 'set_global_assignment -name VERILOG_FILE netopt_hiz.v\n'
    + '\n'.join(pll[b] for b in PLL) + '\n' + asg.stdout + '\n')
ns = 0
for f in sdc:
    if not os.path.exists(f): continue
    t = open(f).read(); t2, k = fix(t)
    if k: shutil.copy(f, f + '.rtl'); open(f, 'w').write(t2); ns += k
print('project: %d instance-array kinds renamed (%s); %d names rewritten in the QSF, %d in the SDC files; %s' % (len(pairs), ', '.join('%s[].%s' % p for p in sorted(pairs)), nq, ns, asg.stderr.strip()))
