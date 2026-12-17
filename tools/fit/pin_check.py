#!/usr/bin/env python3
"""Applied-vs-ignored count for carried-forward location pins (track R).

pin_check.py PINS.qsf LOC.txt
PINS.qsf: the set_location_assignment lines the fit was given (tools/fit/loc_dump.tcl format or hand-written).
LOC.txt:  this fit's placement dump (loc_dump.tcl: "<location> <name>" per line).
A pin is honoured when the cell exists (names compared without entity names) and sits at the pinned site (LAB_X_Y pins: any cell location in that
LAB column/row), moved when the cell exists elsewhere (Quartus overrode or ignored it), and missing when no
cell of that name exists (renamed or synthesised away: Quartus only warns and drops the pin). Prints one
PINS line for result.txt; exits 0 always.
"""
import re
import sys

PIN = re.compile(r'^\s*set_location_assignment\s+(\S+)\s+-to\s+"?([^"]+?)"?\s*$')
XY = re.compile(r'_X(\d+)_Y(\d+)')
ENT = re.compile(r'[A-Za-z0-9_]+:')


def site_xy(s):
    m = XY.search(s)
    return (int(m.group(1)), int(m.group(2))) if m else None


def main():
    if len(sys.argv) != 3:
        print(__doc__)
        return
    pins = []
    try:
        for line in open(sys.argv[1], errors='replace'):
            m = PIN.match(line)
            if m:
                pins.append((m.group(1), m.group(2)))
    except OSError:
        print(f'PINS file {sys.argv[1]} missing: no pins given')
        return
    loc = {}
    try:
        for line in open(sys.argv[2], errors='replace'):
            parts = line.rstrip('\n').split(' ', 1)
            if len(parts) == 2:
                loc[ENT.sub('', parts[1])] = parts[0]
    except OSError:
        print(f'PINS {len(pins)} given: placement dump {sys.argv[2]} missing, not checked')
        return
    hon = moved = missing = 0
    ex = []
    for site, name in pins:
        got = loc.get(ENT.sub('', name))
        if got is None:
            missing += 1
            if len(ex) < 3:
                ex.append(f'missing {name}')
        elif (site.startswith('LAB_') and site_xy(site) == site_xy(got)) or got == site:
            hon += 1
        else:
            moved += 1
            if len(ex) < 3:
                ex.append(f'moved {name} {site}->{got}')
    print(f'PINS {len(pins)} given: honoured {hon}, moved {moved}, missing {missing}'
          + (' (' + '; '.join(ex) + ')' if ex else ''))


if __name__ == '__main__':
    main()
