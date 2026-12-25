#!/usr/bin/env python3
"""A text list of cheats -> the file the Cheat Manager gives a core (CheatManager_Pocket docs/cheat-file.md), for tests:
    cheatfile.py LIST.txt OUT.bin [TAG]      [CODE] or [CODE.1] starts a game, [CODE name] one for the file with that name only, then lines of XXXXXXXX YYYYYYYY; # a remark"""
import struct, sys
def name_sum(n):                         # the name check, over the name without folder and extension
    s = 0
    for b in n.encode(): s = (s * 33 + b) & 0xFFFFFFFF
    return s
def cheat_file(text, tag='NDS'):
    games = []
    for l in text.splitlines():
        l = l.split('#')[0].strip()
        if l.startswith('['): games.append((l.strip('[]'), []))
        elif l: games[-1][1].extend(int(x, 16) for x in l.split())
    head = 32 * (1 + len(games)); names = head + 4 * sum(len(w) for _, w in games); tab = codes = text_ = b''
    for g, w in games:
        g, _, nm = g.partition(' ')
        tab += g.encode().ljust(12, b'\0') + struct.pack('<5I', name_sum(nm), head + len(codes), len(w) // 2, sum(w) & 0xFFFFFFFF, names + len(text_))
        codes += struct.pack(f'<{len(w)}I', *w); text_ += g.encode() + b'\0'
    text_ += b'\0' * (-len(text_) % 4); body = tab + codes + text_
    return struct.pack('<4s4s3I', b'CHT1', tag.encode(), 32, len(games), 32 + len(body)).ljust(32, b'\0') + body
if __name__ == '__main__':
    open(sys.argv[2], 'wb').write(cheat_file(open(sys.argv[1]).read(), *sys.argv[3:4]))
