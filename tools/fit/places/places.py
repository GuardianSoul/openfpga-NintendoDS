#!/usr/bin/env python3
"""places.py OLD.places OLD.vqm NEW.vqm PROJECT.qsf OUT.qsf FREE.txt: a finished fit's cell places for the cells that a changed netlist still has.

OLD.places are the set_location_assignment lines that quartus_cdb --back_annotate=lc wrote for the finished fit, OLD.vqm the netlist it was
made from, NEW.vqm the changed one. A cell keeps its place if both netlists have it under the same name and of the same kind, if the place
is one for that kind (a register that the fitter packed into a DSP block or a RAM has none of its own), if a register's clock, clears,
enable and loads are the same signals (the registers of a LAB share these), and if its whole carry chain keeps its place.
Every other cell stays free, and so do the cells that the fitter makes itself (~DUPLICATE, ~ISCLR_LUT, ~feeder).
A LAB has 46 lines for signals. What its cells read from outside needs one each, and so does a signal that is made in one half of the LAB and read
in the other (ALMs 0-4, 5-9): that count is 47 for the LAB that the fitter refused with 47 (#4528), and at most 50 in the LABs of a finished fit.
Those are legal as they are, but for the ones where the fitter had put cells of its own (copies of registers, mostly), which the new netlist
lacks. There, and where a cell reads other signals now, cells are freed until the count is LINES or less, those that read the most of their own first.
FREE.txt names cells to free besides (the fitter refused them all the same), and a line "sparse N" frees the N LABs that hold the least, with
nothing of a carry chain or a memory in them: the fitter needs whole LABs for what has no place (#4535: 1,872 of 1,848 with 940 cells free).
"""
import re, sys

KIND = {'dffeas': ('FF',), 'cyclonev_lcell_comb': ('LABCELL', 'MLABCELL'), 'cyclonev_mlab_cell': ('MLABCELL', 'MLAB', 'LAB'),
        'cyclonev_ram_block': ('M10K',), 'cyclonev_mac': ('DSP',)}
CONTROL = ('clk', 'clrn', 'aclr', 'ena', 'sclr', 'sload', 'asdata', 'prn', 'aload', 'devclrn', 'devpor')
OUT = ('q', 'combout', 'sumout', 'cout', 'shareout')
BLOCK = re.compile(r'\.(?:port[ab]dataout|result[ab]|dataout)\(\{?(.*?)\}?\s*\)(?=,|\);)', re.S)       # a block's outputs, which may go over several lines
HEAD = re.compile(r'^(dffeas|cyclonev_\w+)\s+\\(\S+)\s+\($')
PORT = re.compile(r'^\s*\.(\w+)\((.*?)\)(?:,|\);)\s*$')
MADE = re.compile(r'~(DUPLICATE|_Duplicate_\d+|ISCLR_LUT|SLOAD_MUX|feeder)')      # what the fitter made itself; the cell without the ending is another one
LINE = re.compile(r'^\s*set_location_assignment\s+(\S+)\s+-to\s+"?(.*?)"?\s*$')


def netlist(f):
    """instance -> (kind, {port: net}); the names a cell can be called by -> instance"""
    cells, names, cur, ports, text = {}, {}, None, None, []
    blocks = {}
    for l in open(f, errors='replace'):
        if cur is None:
            m = HEAD.match(l)
            if m: cur, ports, text = (m[1], m[2]), {}, []
            continue
        text.append(l)
        m = PORT.match(l)
        if m: ports[m[1]] = m[2].strip().lstrip('\\')
        if l.rstrip().endswith(');'):
            cells[cur[1]] = (cur[0], ports)
            if cur[0] in KIND and cur[0] not in ('dffeas', 'cyclonev_lcell_comb'):
                blocks[cur[1]] = [net for n in BLOCK.findall(''.join(text)) for net in re.findall(r'\\(\S+)', n)]
            cur = None
    # its own name goes before that of an output: Add3~6 is the carry out of the cell Add3~5, and Quartus uses either
    for i in cells: names[i] = i
    for i in cells: names.setdefault(re.sub(r'(~I|_I)$', '', i), i)
    for i, (k, p) in cells.items():
        for n in [p[o] for o in OUT if o in p] + blocks.get(i, []): names.setdefault(n, i)
    return cells, names


def chains(cells):
    """instance -> its carry chain's number, for the cells that have a carry in or out"""
    src = {p['cout']: i for i, (k, p) in cells.items() if 'cout' in p}
    up = {i: src.get(p['cin']) for i, (k, p) in cells.items() if 'cin' in p}
    first = {}
    for i in set(up) | set(src.values()):
        way = []
        j = i
        while j is not None and j not in first: way.append(j); j = up.get(j)
        r = first[j] if j is not None else way[-1]
        for w in way: first[w] = r
    return first


LINES = 44         # of 46: the count is not the fitter's own in every LAB
OUTPUT = OUT + ('lut_mask', 'is_wysiwyg', 'power_up', 'extended_lut', 'shared_arith', 'dont_touch')
FIXED = ("1'b0", "1'b1", 'gnd', 'vcc', '')
SPOT = re.compile(r'(FF|LABCELL|MLABCELL)_(X\d+_Y\d+)_N(\d+)$')


def crowded(cells, place, vqm, sure):
    """instances to free so that each LAB's kept cells need no more than LINES lines; the LABs in sure stay as they are"""
    alias = {}
    for l in open(vqm, errors='replace'):
        m = re.match(r'^assign\s+\\?(\S+)\s+=\s+~?\s*\\?(\S+?)\s*;', l)
        if m: alias[m[1]] = m[2]

    def net(n):
        while n in alias: n = alias[n]
        return n
    made = {net(p[o]): i for i, (k, p) in cells.items() for o in OUT if o in p}
    spot = {i: SPOT.match(p) for i, p in place.items() if cells[i][0] in ('dffeas', 'cyclonev_lcell_comb')}
    spot = {i: (m[2], int(m[3]) // 6) for i, m in spot.items() if m}
    reads = {}
    for i in spot:
        reads[i] = {(port == 'd', net(n)) for port, n in cells[i][1].items() if port not in OUTPUT and port not in ('clk', 'cin', 'sharein', 'devclrn', 'devpor')
                    and net(n) not in FIXED}
    labs = {}
    for i in reads: labs.setdefault(spot[i][0], set()).add(i)

    def need(group):
        lines = set()
        for i in group:
            for d, n in reads[i]:
                m = made.get(n)
                if m not in group: lines.add(n)
                elif (spot[m][1] < 5) != (spot[i][1] < 5): lines.add(n)      # (a register's data from a LUT of its own ALM needs none either way)
        return lines
    freed, over = set(), 0
    for lab, group in labs.items():
        if lab in sure or len(need(group)) <= LINES: continue
        over += 1
        while len(need(group)) > LINES:
            best = min(group, key=lambda i: (len(need(group - {i})), i))
            group = group - {best}; freed.add(best)
    return freed, over


def sparse(cells, keep, chain, count):
    """instances of the count LABs that hold the least"""
    labs, bad = {}, set()
    for i, (p, name) in keep.items():
        m = re.search(r'_(X\d+_Y\d+)_N(\d+)$', p)
        if not m or cells[i][0] in ('cyclonev_ram_block', 'cyclonev_mac'): continue
        if cells[i][0] == 'cyclonev_mlab_cell' or i in chain: bad.add(m[1])
        labs.setdefault(m[1], {})[i] = int(m[2]) // 3            # half an ALM
    order = sorted((len(set(v.values())), len(v), lab) for lab, v in labs.items() if lab not in bad)
    return {i for _, _, lab in order[:count] for i in labs[lab]}


def main():
    old_places, old_vqm, new_vqm, project, out = sys.argv[1:6]
    asked = {l.strip() for l in open(sys.argv[6])} - {''}
    empty = max([int(l.split()[1]) for l in asked if re.match(r'sparse \d+$', l)] or [0])
    old, oname = netlist(old_vqm)
    new, nname = netlist(new_vqm)
    given = {m[2] for m in map(LINE.match, open(project, errors='replace')) if m}
    keep, count, why, also = {}, {}, {}, {}

    def no(reason, name): count[reason] = count.get(reason, 0) + 1; why.setdefault(reason, []).append(name)
    lines = [m for m in map(LINE.match, open(old_places, errors='replace')) if m and not m[1].startswith(('PIN_', 'IO'))]
    known = {}         # a place in a LAB -> does one of the netlist's cells stand there, or one that the fitter made?
    for m in lines:
        place, name = m[1], m[2]
        if SPOT.match(place): known.setdefault(place, False)
        kind, own = place.split('_X')[0], name
        if MADE.search(name) and name not in oname: no('made by the fitter', name); continue
        if name not in oname:                      # one line for each output of a memory slice, a DSP block or an ALM: name~PORTBDATAOUT3, name_ICOUT
            cut = re.sub(r'(~|_I)[A-Z][A-Z_]*\d*$', '', name)
            if cut in oname: name = cut
        o, n = oname.get(name), nname.get(name)
        if o is not None and place in known: known[place] = True
        if o is None: no('made by the fitter', name); continue
        if n in keep:
            if keep[n][0] != place: no('with two places', name)
            else: also[n].append(own)
            continue
        if n is None: no('not in the new netlist', name); continue
        if old[o][0] != new[n][0]: no('of another kind now', name); continue
        if kind not in KIND.get(old[o][0], ()): no('no place of its own (%s on %s)' % (old[o][0], kind), name); continue
        if old[o][0] == 'dffeas' and any(old[o][1].get(c) != new[n][1].get(c) for c in CONTROL): no('with other control signals', name); continue
        if name in given: no('placed by the project already', name); continue
        if n in asked: no('in a LAB that the fitter refused', name); continue
        keep[n] = (place, name); also[n] = [own]
    co, cn = chains(old), chains(new)
    members = {}
    for i, r in cn.items(): members.setdefault(r, []).append(i)
    before = {}
    for i, r in co.items(): before.setdefault(r, []).append(i)
    before = {frozenset(v) for v in before.values()}
    for r, v in members.items():
        if frozenset(v) in before and all(i in keep for i in v): continue
        for i in v:
            if i in keep: no('in a carry chain that is not the same', keep[i][1]); del keep[i]
    # a carry chain goes as a whole, so a freed cell frees its chain
    lab = lambda place: SPOT.match(place)[2]
    other = {lab(p) for p, there in known.items() if not there}
    other |= {lab(p) for i, (p, name) in keep.items() if SPOT.match(p) and old[oname[name]][1] != new[i][1]}
    tight, over = crowded(new, {i: v[0] for i, v in keep.items()}, new_vqm, {lab(p) for p in known} - other)
    for i in set(tight): tight.update(members.get(cn.get(i), ()))
    for i in tight & set(keep): no('in one of %d LABs with too many signals' % over, keep[i][1]); del keep[i]
    for i in sparse(new, keep, cn, empty): no('in one of the %d LABs that hold the least' % empty, keep[i][1]); del keep[i]
    full = {m[1] for p, name in keep.values() for m in [re.search(r'_(X\d+_Y\d+)_N\d+$', p)] if m and not p.startswith(('M10K', 'DSP'))}
    with open(out, 'w') as f:
        # every name that the list has for it, and the cell's own: Quartus knows a cell by the net it drives, but where that net went into the
        # register beside it (Add18~1, rgb[12]) only by the others, and leaves a line with an unknown name out (#4531: 1,706 of them)
        for n, (place, name) in keep.items():
            for x in dict.fromkeys([n, re.sub(r'(~I|_I)$', '', n)] + also[n]):
                if nname.get(x, n) == n: f.write('set_location_assignment %s -to "%s"\n' % (place, x))
    of = {k: sum(c[0] == k for c in new.values()) for k in KIND}
    got = {k: sum(new[n][0] == k for n in keep) for k in KIND}
    print('%d of %d places taken over; ' % (len(keep), len(lines)) + ', '.join('%s %d of %d' % (k.replace('cyclonev_', ''), got[k], of[k]) for k in KIND))
    print('new cells: %d; gone: %d; LABs with a kept cell: %d, of %d; without a place: %d logic cells, %d registers' % (len(set(new) - set(old)), len(set(old) - set(new)),
          len(full), len({lab(p) for p in known} | full), of['cyclonev_lcell_comb'] - got['cyclonev_lcell_comb'], of['dffeas'] - got['dffeas']))
    for k, v in sorted(count.items(), key=lambda x: -x[1]): print('  not taken: %5d %s, as %s' % (v, k, '; '.join(why[k][:3])))
    # most of the cells must be there, or the names are not what this script expects
    return 0 if len(keep) > 0.8 * (of['dffeas'] + of['cyclonev_lcell_comb']) * 0.9 else 1


if __name__ == '__main__': sys.exit(main())
