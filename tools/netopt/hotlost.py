#!/usr/bin/env python3
"""hotlost.py HOT.txt NET.pkl: which lines of a list (hotsoon.txt) name something the netlist (vqm.py) does not have: for a list that
moves to other RTL. sooner.py passes over such a line without a word, and what it was about is then neither made sooner nor kept from
getting later. First the names that are there but for the hash Quartus makes of a memory's parameters (altsyncram_a152): rename those
lines (left alone: names the list has under the new hash as well). Then the others, by bus."""
import sys, os, re, collections
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL
from sooner import Smooth, ends, hot
HASH = re.compile(r'\b(altsyncram|dpram|altdpram)_\w+(?=:auto_generated)')
def lost(names, have, known=()):
    """([(name, the netlist's name for it)], [names it has under no hash either]); KNOWN: names that have a line already"""
    now = {HASH.sub(r'\1_', x): x for x in have}; gone = [x for x in names if x not in have]; to = {x: now.get(HASH.sub(r'\1_', x)) for x in gone}
    return [(x, y) for x, y in to.items() if y and y not in names and y not in known], [x for x, y in to.items() if not y]
if __name__ == '__main__':
    START, CK, LIMIT = hot(sys.argv[1]); N = NL(sys.argv[2]); have = set()
    for name, ck, nets, n in ends(Smooth(N, START, Smooth.COLD)):
        have.add(name)
        if '~' not in name: have.add(N.cells[n]['ports']['q'][0])
    for what, D in (('limits', LIMIT), ('free', LIMIT.free)):
        moved, gone = lost(D, have, set(LIMIT) | set(LIMIT.free)); print('%s: %d names, %d to rename, %d the netlist does not have' % (what, len(D), len(moved), len(gone)))
        for x, y in moved: print('  %s\n    now %s' % (x, y))
        for x, n in collections.Counter(re.sub(r'\[\d+\]$', '', x) for x in gone).most_common(): print('  %3d  %s' % (n, x))
