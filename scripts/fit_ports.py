#!/usr/bin/env python3
"""fit_ports.py TOP FILE...: the port names of module TOP (an ANSI header), one a line"""
import re, sys
for f in sys.argv[2:]:
    t = re.sub(r'//[^\n]*|/\*.*?\*/|\(\*.*?\*\)', '', open(f, errors='replace').read(), flags=re.S)
    m = re.search(r'\bmodule\s+' + sys.argv[1] + r'\b', t)
    if not m: continue
    i, lists = m.end(), []
    while t[i] != ';':                                  # the header's parenthesised lists: #(parameters) (ports)
        if t[i] == '(':
            j, d = i, 0
            while True:
                d += (t[j] == '(') - (t[j] == ')')
                j += 1
                if d == 0: break
            lists.append(t[i + 1:j - 1]); i = j
        else: i += 1
    ports = [re.sub(r'\[[^\]]*\]|=.*', '', p, flags=re.S).split() for p in re.split(r',(?![^\[{(]*[\]})])', lists[-1])]
    print('\n'.join(p[-1] for p in ports if p and not p[0].startswith('`')))
    sys.exit()
sys.exit(f'fit_ports.py: module {sys.argv[1]} not found')
