#!/usr/bin/env python3
"""Parse a Quartus VQM (post-map WYSIWYG netlist) into cells; pickle for the census scripts."""
import re, sys, pickle, collections
CELL = re.compile(r'^(dffeas|cyclonev_\w+) (.+?) \($')
PORT = re.compile(r'\.(\w+)\(((?:[^()]|\([^()]*\))*)\)')
def sigs(s):
    s = s.strip()
    if s.startswith('{'):
        s = s[1:-1]
    out = []
    i = 0; n = len(s)
    while i < n:
        c = s[i]
        if c in ' ,\n\t':
            i += 1; continue
        if c == '\\':
            j = s.find(' ', i)
            if j < 0: j = n
            out.append(s[i+1:j]); i = j + 1
        else:
            j = i
            while j < n and s[j] not in ', \n\t': j += 1
            out.append(s[i:j]); i = j
    return out
def parse(path):
    cells = {}       # name -> dict(type, ports{name:[sigs]}, params{})
    alias = {}       # sig -> (base, inv)
    cur = None; buf = []
    with open(path, errors='replace') as f:
        for line in f:
            line = line.rstrip('\n')
            # (quartus_cdb writes a few net names with a space after the hierarchy bar: not legal, repaired here)
            if ' renamed_net_' in line:
                line = line.replace('| renamed_net_', '|renamed_net_').replace('__ALT_INV__ renamed_net_', '__ALT_INV__renamed_net_')
            if cur is None:
                m = CELL.match(line)
                if m:
                    cur = (m.group(1), m.group(2).lstrip('\\').strip()); buf = []
                    continue
                if line.startswith('defparam '):
                    # defparam \inst .param = value;
                    m = re.match(r'defparam (.+?) \.(\w+) = (.*);$', line)
                    if m:
                        inst = m.group(1).lstrip('\\').strip()
                        if inst in cells:
                            cells[inst]['params'][m.group(2)] = m.group(3).strip('"')
                    continue
                if line.startswith('assign '):
                    m = re.match(r'assign (.+?) = (~ )?(.+?);$', line)
                    if m:
                        a = m.group(1).lstrip('\\').strip(); b = m.group(3).lstrip('\\').strip()
                        alias[a] = (b, bool(m.group(2)))
                    continue
            else:
                buf.append(line)
                if line.endswith(');'):
                    body = '\n'.join(buf)
                    ports = {}
                    for pm in PORT.finditer(body):
                        ports[pm.group(1)] = sigs(pm.group(2))
                    cells[cur[1]] = {'type': cur[0], 'ports': ports, 'params': {}}
                    cur = None
    return cells, alias
if __name__ == '__main__':
    cells, alias = parse(sys.argv[1])
    pickle.dump((cells, alias), open(sys.argv[2], 'wb'))
    c = collections.Counter(v['type'] for v in cells.values())
    print(c, len(alias))
