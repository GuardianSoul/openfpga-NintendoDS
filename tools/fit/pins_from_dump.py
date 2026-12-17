#!/usr/bin/env python3
"""Make a carried-forward pin file from a fit's placement dump (track R).

pins_from_dump.py FIT.rpt arm9_loc.qsf > tools/fit/arm9_pins.qsf
loc_dump.tcl names registers with entity names (get_node_info -name) but RAM / DSP blocks without them
(get_cell_info -name: "ic|ds|...|u_mem9|wb_m_rtl_0|auto_generated|ram_block1a0"). This restores the entity
names of the block pins from the same fit's report (RAM and DSP summaries) and the register names, so every
pin uses the full "core_top:ic|nds_top:ds|..." form of the existing location assignments. Unconverted pins
are kept as they are and counted on stderr.
"""
import re
import sys


def strip(s):
    return re.sub(r'[A-Za-z0-9_]+:', '', s)


def main():
    rpt, dump = sys.argv[1:3]
    full = {}

    def learn(name):
        parts = name.split('|')
        for k in range(1, len(parts) + 1):
            p = '|'.join(parts[:k])
            full.setdefault(strip(p), p)

    for line in open(rpt, errors='replace'):
        m = re.match(r';\s*(core_top:ic\|\S*)\s*;', line)
        if m:
            learn(m.group(1))
    lines = open(dump).readlines()
    pin = re.compile(r'set_location_assignment (\S+) -to "(.*)"$')
    for line in lines:
        m = pin.match(line.rstrip('\n'))
        if m and m.group(2).startswith('core_top:'):
            learn(m.group(2))
    conv = miss = 0
    for line in lines:
        m = pin.match(line.rstrip('\n'))
        if m and not m.group(2).startswith('core_top:'):
            n = m.group(2).split('|')
            for k in range(len(n), 0, -1):
                p = '|'.join(n[:k])
                if p in full:
                    line = 'set_location_assignment %s -to "%s"\n' % (m.group(1), '|'.join([full[p]] + n[k:]))
                    conv += 1
                    break
            else:
                miss += 1
        sys.stdout.write(line)
    print(f'pins_from_dump: {conv} block pins given entity names, {miss} unconverted', file=sys.stderr)


if __name__ == '__main__':
    main()
