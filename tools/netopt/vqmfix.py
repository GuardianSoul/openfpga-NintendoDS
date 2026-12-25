#!/usr/bin/env python3
"""Make a quartus_cdb --vqm netlist readable by quartus_map again (text level, nothing else changes):
  - cyclonev_mlab_cell: the writer pads the address and data ports to the cell's physical widths while the parameters
    give the logical ones; cut each port list to its logical width (the used signals are the last ones of each list)
  - the fractional PLL's 32-bit division is written as a signed number; write it unsigned
  - some renamed nets are written with a space inside the name; close it
  - names with a numeric member (state .01) are renamed (_01)
  - an index inside a path (a generate array) loses its brackets: quartus_map's name processing stops on them
  - an atom with registers of its own (RAM block, MLAB cell, DDIO, DSP) keeps its plain name: see ATOMS below
  - undriven pins: see RTL_MAP_LOG below
usage: [RTL_MAP_LOG=map.log] [RENAMES=out.txt] vqmfix.py IN.vqm OUT.vqm"""
import os, re, sys
src = open(sys.argv[1]).read()
assert 'cyclonev_fractional_pll ' not in src, 'PLL atoms must be replaced by the RTL PLLs first (pllrtl.py)'
# the writer puts a space inside some renamed nets' names, which ends the escaped identifier early
src = src.replace('| renamed_net_', '|renamed_net_').replace('__ALT_INV__ renamed_net_', '__ALT_INV__renamed_net_')
# state names with a numeric member (targ_st.01) stop quartus_map's name processing ("Cannot get member name")
MODE = sys.argv[5] if len(sys.argv) > 5 else 'g'
ids = set(re.findall(r'\\\S+', src))
ren = {}
for t in ids:
    u = re.sub(r'\.(\d)', r'_\1', t)
    if 'd' in MODE: u = u.replace('.', '_')
    if 'c' in MODE: u = u.replace(':', '_')
    if 'b' in MODE:                      # brackets in the path part (instance arrays), not the node's own bit index
        k = u.rfind('|')
        if k > 0: u = u[:k].replace('[', '_').replace(']', '') + u[k:]
    if 'B' in MODE: u = u.replace('[', '_').replace(']', '_')
    if 'p' in MODE: u = u[0] + u[1:].replace('|', '_')
    if 't' in MODE: u = u.replace('~', '_')
    if 'g' in MODE:                      # only this: an index inside the path (a generate array) loses its brackets
        k = t.rfind('|'); u = (t[:k].replace('[', '_').replace(']', '') + t[k:]) if k > 0 else t
    if os.environ.get('REN'): u = eval(os.environ['REN'])(t)
    if u != t:
        assert u not in ids, u
        ren[t] = u
# ATOMS. The writer calls an instance NAME~I when a net, the atom's first output, has the atom's own name, and
# quartus_map takes the instance's name for the atom it reads. For a logic cell or a register that changes nothing
# anyone refers to. A RAM block, MLAB cell, DDIO or DSP atom has registers of its own, which the timing analyzer
# names after the atom (NAME~porta_address_reg0 ...): read as NAME~I they would be NAME~Iporta_address_reg0, and
# the constraint files' filters on RAM ports (the fitter guides, "*~porta_*") would no longer match them: fit #4242
# ran without seven of its 66 guides that way. So such an instance is written under the atom's name, NAME, and the one
# net of that name as NAME~OUT. Net names are not referred to anywhere (rtcheck.py compares nets by their drivers).
ATOMS = ('cyclonev_ram_block', 'cyclonev_mlab_cell', 'cyclonev_ddio_out', 'cyclonev_mac')
atom = {}
for m in re.finditer(r'^(?:%s) (\\\S+)~I \($' % '|'.join(ATOMS), src, re.M):
    net = m.group(1); inst = net + '~I'
    assert net in ids and inst not in atom, inst
    name = ren.get(net, net)                    # the atom's name, with the path's instance-array indexes rewritten
    atom[inst] = name; atom[net] = name + '~OUT'
full = dict(ren); full.update(atom)
assert len(set(full.values())) == len(full), 'two names renamed to one'
for u in full.values(): assert u not in ids or u in full, u                     # (a plain NAME was the net's, renamed too)
src = re.sub(r'\\\S+', lambda m: full.get(m.group(0), m.group(0)), src)
if os.environ.get('RENAMES'): open(os.environ['RENAMES'], 'w').write(''.join('%s %s\n' % (k[1:], v[1:]) for k, v in sorted(ren.items())))
print('renamed', len(ren), 'names with a numeric member or an index in the path;', len(atom) // 2, 'RAM, MLAB, DDIO and DSP atoms written under their plain names')
src = src.split('\n')
# pass 1: logical widths of every MLAB cell
aw = {}; dw = {}
pd = re.compile(r'^defparam (\S+) \.(address_width|data_width) = (\d+);$')
for l in src:
    if l.startswith('defparam ') and ('.address_width' in l or '.data_width' in l):
        m = pd.match(l)
        if m: (aw if m.group(2) == 'address_width' else dw)[m.group(1)] = int(m.group(3))
macw = {}
pm = re.compile(r'^defparam (\S+) \.(ax_width|ay_scan_in_width|az_width|bx_width|by_width|bz_width) = (\d+);$')
for l in src:
    if l.startswith('defparam ') and '_width = ' in l:
        m = pm.match(l)
        if m: macw.setdefault(m.group(1), {})[m.group(2)[:2]] = int(m.group(3))
pllk = {}
for l in src:
    if '.pll_fractional_division = -' in l:
        m = re.match(r'^defparam (\S+) \.pll_fractional_division = (-\d+);$', l)
        pllk[m.group(1)] = int(m.group(2)) + (1 << 32)
out = []
i = 0; n = len(src); nml = 0; npll = 0; nmif = 0; nmac = 0
PLLDIV = sys.argv[3] if len(sys.argv) > 3 else 'K'
PLLSTR = len(sys.argv) > 4
def cut(body, port, w):
    """keep the last w signals of .port({...}) in a cell's text"""
    m = re.search(r'\.' + port + r'\(\{(.*?)\}\)', body, re.S)
    if not m: return body
    sig = [s.strip() for s in m.group(1).replace('\n', ' ').split(',')]
    keep = sig[-w:]
    return body[:m.start()] + '.' + port + '({' + ' ,'.join(keep) + ' })' + body[m.end():]
while i < n:
    l = src[i]
    if l.startswith('cyclonev_mlab_cell '):
        name = l.split()[1]
        j = i
        while not src[j].endswith(');'): j += 1
        body = '\n'.join(src[i:j + 1])
        a = aw[name]; d = dw[name]
        for p in ('portaaddr', 'portbaddr'): body = cut(body, p, a)
        for p in ('portadatain', 'portbdataout'): body = cut(body, p, d)
        out.append(body); nml += 1; i = j + 1; continue
    if l.startswith('cyclonev_mac '):
        # the DSP atom's operand ports are padded the same way; its *_width parameters give the used widths
        name = l.split()[1]
        j = i
        while not src[j].endswith(');'): j += 1
        body = '\n'.join(src[i:j + 1])
        for pn, w in macw.get(name, {}).items(): body = cut(body, pn, w)
        out.append(body); nmac += 1; i = j + 1; continue
    if '.pll_fractional_division = -' in l:
        m = re.match(r'^(defparam .* \.pll_fractional_division = )(-\d+);$', l)
        l = m.group(1) + PLLDIV.replace('K', str(int(m.group(2)) + (1 << 32))) + ';'; npll += 1
    if PLLSTR and l.startswith('defparam ') and l.endswith(" .pll_fractional_division_string = \"'0'\";") and l.split()[1] in pllk:
        l = l.replace("\"'0'\"", '"%d"' % pllk[l.split()[1]])
    if l.startswith('defparam ') and ' .init_file = "db/' in l:
        l = l.replace(' .init_file = "db/', ' .init_file = "mif/'); nmif += 1
    out.append(l); i += 1
# pins. The writer puts "assign PIN = vcc;" both for a pin the design drives high and for a pin it leaves undriven
# (1'bz in the RTL, which the normal flow builds as an open-drain output that never pulls); read back, both would be
# driven high. The normal flow's own synthesis log tells them apart: it lists every constant pin ("stuck at").
# A pin tied to a constant here that the log does not list with that value is undriven, and is written the way the
# RTL has it: a 1'bz assignment in a module below the top level (netopt_hiz, which project.py adds to the project).
# Quartus then builds the pin exactly as in the normal flow. (An open-drain buffer primitive written here instead
# is electrically the same, but the fitter marks an output pin fed by one as "TRI Primitive": fit #4242, 4 pins.)
RTLMAP = os.environ.get('RTL_MAP_LOG')
if RTLMAP:
    stuck = dict(re.findall(r'Warning \(13410\): Pin "([^"]+)" is stuck at (VCC|GND)', open(RTLMAP, errors='replace').read()))
    hdr = '\n'.join(out[:5000]); ports = set()
    for m in re.finditer(r'^(?:input|output|inout)\s+(?:\[[^\]]*\]\s*)?([^;]+);', hdr, re.M): ports.add(m.group(1).strip())
    nz = 0; nk = 0; res = []; hiz = set()
    for l in out:
        m = re.match(r'^assign\s+([A-Za-z_][A-Za-z0-9_]*)(\[\d+\])?\s*=\s*(vcc|gnd);$', l)
        if not m or m.group(1) not in ports: res.append(l); continue
        pin = m.group(1) + (m.group(2) or ''); val = m.group(3).upper()
        if stuck.get(pin) == val: nk += 1; res.append(l); continue
        assert pin not in stuck and val == 'VCC', 'pin %s: tied to %s here, %s in the normal flow' % (pin, val, stuck.get(pin))
        nm = 'netopt_hiz_' + re.sub(r'[^A-Za-z0-9_]', '_', pin).rstrip('_')          # no "~" in the name of a user instance
        assert nm not in hiz, nm
        hiz.add(nm); res += ['netopt_hiz %s (' % nm, '\t.o(%s));' % pin, '']
        nz += 1
    assert nk == len(stuck), 'constant pins: %d here, %d in the normal flow' % (nk, len(stuck))
    out = res
    print('pins: %d constant as in the normal flow, %d undriven written as high-impedance assignments (netopt_hiz)' % (nk, nz))
open(sys.argv[2], 'w').write('\n'.join(out))
print('mlab cells', nml, 'dsp atoms', nmac, 'pll values', npll, 'init files', nmif)
