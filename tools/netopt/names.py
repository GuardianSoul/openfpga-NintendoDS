#!/usr/bin/env python3
"""names.py REGISTERS.txt: are the registers there that the checks of the two-clock constraints go by (twoclock.py, firstedge.py)? REGISTERS.txt has the
name of every register after the synthesis, one a line. Those checks look for a state machine's states or a divider's operands by name; a change of the
RTL can give them another (a state machine Quartus no longer codes with one register a state, #4673; a block put round an instance, #4678), and then a
true constraint is refused or a constraint is lost without a word, hours into a build. One line for each: `name found: ...` or `name missing: ...`.
What is missing need not be a fault: a unit can be left out. tools/ds/prequeue.py compares with the build before."""
import os, re, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import firstedge, twoclock
def main(argv):
    regs = [l.strip() for l in open(argv[1]) if l.strip()]; bad = 0
    ends = {'|'.join(p.split(':')[-1] for p in r.split('|')) for r in regs}                           # as xrob.py's short(): the instance, not its entity
    there = lambda t: any(x == t or x.endswith('|' + t) for x in ends)
    for what, rx in twoclock.names():
        ok = any(re.search(rx, r) for r in regs); bad += not ok
        print('name %s: %s, registers %s' % ('found' if ok else 'missing', what, rx.replace(twoclock.FE, '').replace('\\', '').rstrip('$')))
    for what, sets in firstedge.names():
        ok = any(all(there(t) for t in s) for s in sets); bad += not ok
        print('name %s: %s, %s' % ('found' if ok else 'missing', what, ' or '.join(' + '.join(s) for s in sets)))
    print('names: %d registers, %d missing' % (len(regs), bad))
if __name__ == '__main__': main(sys.argv)
