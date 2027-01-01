#!/usr/bin/env python3
"""ARM7 cycles an operation of the timing kernels: rows.py DIR BUILD... (run.sh time) beside the DS's (docs/ds-rules.md R181-R186)"""
import re, sys
from pathlib import Path
O = Path(sys.argv[1]); B = sys.argv[2:]; names = (O / 'time.names').read_text().split('\n')[:-1]; cnt = [int(x) for x in (O / 'time.counts').read_text().split()]
DS = {'ALU': 2.23, 'W LDR main': 9.04, 'W LDR main, new line': 9.04, 'W STR main': 9.0, 'W STR main, new line': 9.0, 'W LDM4 main': 15.0, 'W STM4 main': 15.0, 'W SWP main': 18.0, 'W LDR VRAM': 4.06, 'W STR VRAM': 3.06}
DS.update({'shift by a register': 9.23, 'MUL 32': 10.23, 'STR WRAM': 9.23, 'LDR WRAM': 9.22, 'B stride 4': 14.1})
DS.update({'halt': 11.0, 'SPI 4 MHz arm': 85, 'SPI 4 MHz thumb': 84, 'SPI 2 MHz arm': 148, 'SPI 2 MHz thumb': 147, 'SPI 1 MHz arm': 274, 'SPI 1 MHz thumb': 273})
DS.update({n: 2 if 'use' in n else 1 for n in names if n.startswith('skip ')})      # (ARM's manual, not measured)
def m(c):
    r = {}
    for l in (O / f'time.{c}.txt').read_text().splitlines():
        g = re.match(r'MARK (\d+) (\d+)', l)
        if g: r[int(g[1])] = int(g[2])          # (the last pass's)
        if l.startswith('WAKE'): w = int(l.split()[1])
        if g and int(g[1]) == 2 * names.index('halt') + 1: r[2 * names.index('halt')] = w
    return r
X = [m(b) for b in B]
print(f'{"ARM7 cycles an operation":28s} {"DS":>6s} ' + ' '.join(f'{b:>8s}' for b in B))
for i, n in enumerate(names):
    print(f'{n:28s} ' + (f'{DS[n]:6.2f} ' if n in DS else '     - ') + ' '.join(f'{(x.get(2*i+1, 0) - x.get(2*i, 0)) / 2 / cnt[i]:8.2f}' for x in X))
