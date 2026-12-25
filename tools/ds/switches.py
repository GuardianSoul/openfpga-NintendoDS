#!/usr/bin/env python3
"""The switches of core_top_ds.sv that the SD package must match: CHEATS (its program and slots), GBA_CART (the slot's power).
  switches.py [core_top_ds.sv]            package.py's flags for this source (scripts/build_ds.sh)
  switches.py --line [core_top_ds.sv]     the line for result.txt, which package_release.py reads"""
import re
import sys
from pathlib import Path

SRC = Path(__file__).resolve().parents[2] / 'rtl/pocket/core_top_ds.sv'
FLAGS = {'CHEATS': '--cheats', 'GBA_CART': '--gba-cart'}


def read(src=SRC):
    t = re.sub(r'//[^\n]*', '', Path(src).read_text())
    out = {}
    for n in FLAGS:
        m = re.findall(rf"\bparameter\b[^,;()=]*\b{n}\s*=\s*(?:\d*'[bd])?(\d+)\s*[,;)]", t)
        if len(m) != 1:
            raise SystemExit(f'{src}: {len(m)} readable values of {n}')
        out[n] = int(m[0])
    return out


def from_result(text):              # result.txt's line, None before 2026-12-23
    m = re.search(r'^SWITCHES (.*)$', text, re.M)
    return {k: int(v) for k, v in (x.split('=') for x in m[1].split())} if m else None


if __name__ == '__main__':
    a = [x for x in sys.argv[1:] if x != '--line']
    s = read(*a[:1])
    print('SWITCHES ' + ' '.join(f'{k}={v}' for k, v in s.items()) if '--line' in sys.argv else ' '.join(FLAGS[k] for k, v in s.items() if v))
