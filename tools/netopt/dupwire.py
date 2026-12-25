#!/usr/bin/env python3
"""dupwire.py NET.vqm: a wire declared twice, word for word, keeps its first declaration (rewritten in place).
A step that removes a cell leaves the declaration of its net; a later step may take the name again (restruct.py's netopt_h<n>) and
declare it once more. The net has one driver, but quartus_map refuses the second declaration (#4415). Nothing else is touched."""
import sys
p = sys.argv[1]; L = open(p).read().split('\n'); seen = set(); out = []; gone = []
for l in L:
    if l.startswith('endmodule'): seen.clear()
    if l.startswith('wire ') and l.rstrip().endswith(';'):
        if l in seen: gone.append(l); continue
        seen.add(l)
    out.append(l)
if gone: open(p, 'w').write('\n'.join(out))
print('dupwire: %d wires declared twice%s' % (len(gone), ': ' + ', '.join(g[5:].rstrip(' ;')[-60:] for g in gone[:6]) if gone else ''))
