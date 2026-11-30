#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Make release/docs/games.tsv, the game list behind the DS game list page.

Reads libretro-database's No-Intro based "Nintendo - Nintendo DS" list (CC BY-SA
4.0), either the clrmamepro .dat from the libretro-database repository or the
.rdb RetroArch installs, and writes one "code<TAB>region<TAB>name" line per
cartridge release, sorted by name. code is the four-character game code on
the cartridge label (NTR-CPUE-USA); region is USA, Europe, Japan or Other.
The page's search and grouping (release/docs/compat.js) read it.

  python3 tools/compat_page/make_compat_games.py "Nintendo - Nintendo DS.dat" release/docs/games.tsv
"""
import argparse
from pathlib import Path
import re
import struct

GAME = re.compile(r'^game \(\n\tname "((?:[^"\\]|\\.)*)"\n((?:\t.*\n)*?)\)', re.M)
CODE = re.compile(r'^[A-Z0-9]{4}$')
REGIONS = {'USA': 'USA', 'Canada': 'USA', 'Europe': 'Europe', 'UK': 'Europe', 'Germany': 'Europe',
           'France': 'Europe', 'Italy': 'Europe', 'Spain': 'Europe', 'Netherlands': 'Europe',
           'Sweden': 'Europe', 'Scandinavia': 'Europe', 'Japan': 'Japan'}
# Not games, or not for the DS: DSi-only titles have their own list.
SKIP = re.compile(r'\((?:Demo|Kiosk|Beta|Proto|Sample|Debug|Program|Test Program|Video|Unl)\b[^)]*\)|\[BIOS\]', re.I)
HEADER = ('# Nintendo DS game codes, regions and names, from libretro-database\n'
          '# (https://github.com/libretro/libretro-database, CC BY-SA 4.0,\n'
          '# https://creativecommons.org/licenses/by-sa/4.0/), which builds on\n'
          '# No-Intro. Made by tools/compat_page/make_compat_games.py; this file\n'
          '# is CC BY-SA 4.0 too.\n')


def regions_of(name):
    """The page's regions a release is sold in, from its No-Intro tags."""
    found = []
    for tag in re.findall(r'\(([^)]*)\)', name):
        for place in (p.strip() for p in tag.split(',')):
            region = REGIONS.get(place) or ('Other' if place in ('Korea', 'China', 'Taiwan', 'Australia', 'Asia',
                                                                 'Brazil', 'Russia', 'World') else '')
            if place == 'World':
                found += ['USA', 'Europe', 'Japan']
            elif region:
                found.append(region)
    return list(dict.fromkeys(found))


def from_dat(text):
    for match in GAME.finditer(text):
        serial = re.search(r'^\tserial "([^"]*)"', match.group(2), re.M)
        yield match.group(1).replace('\\"', '"'), serial.group(1) if serial else ''


def msgpack(data, i):
    """One msgpack value of a RetroArch .rdb at i: (value, next i)."""
    t = data[i]
    i += 1
    if t <= 0x7f or t >= 0xe0:
        return (t if t <= 0x7f else t - 256), i
    if 0x80 <= t <= 0x8f or t in (0xde, 0xdf):
        n, i = (t & 15, i) if t <= 0x8f else (struct.unpack('>H', data[i:i + 2])[0], i + 2) if t == 0xde \
            else (struct.unpack('>I', data[i:i + 4])[0], i + 4)
        out = {}
        for _ in range(n):
            key, i = msgpack(data, i)
            out[key], i = msgpack(data, i)
        return out, i
    if 0x90 <= t <= 0x9f:
        out = []
        for _ in range(t & 15):
            value, i = msgpack(data, i)
            out.append(value)
        return out, i
    if 0xa0 <= t <= 0xbf:
        return data[i:i + (t & 31)].decode('utf-8', 'replace'), i + (t & 31)
    sizes = {0xc4: 1, 0xc5: 2, 0xc6: 4, 0xd9: 1, 0xda: 2, 0xdb: 4}
    if t in sizes:
        w = sizes[t]
        n = int.from_bytes(data[i:i + w], 'big')
        raw = data[i + w:i + w + n]
        return (raw if t <= 0xc6 else raw.decode('utf-8', 'replace')), i + w + n
    if t in (0xcc, 0xcd, 0xce, 0xcf):
        w = {0xcc: 1, 0xcd: 2, 0xce: 4, 0xcf: 8}[t]
        return int.from_bytes(data[i:i + w], 'big'), i + w
    if t == 0xc0:
        return None, i
    if t in (0xc2, 0xc3):
        return t == 0xc3, i
    raise ValueError(f'unknown msgpack type {t:#x} at {i - 1}')


def from_rdb(data):
    if data[:8] != b'RARCHDB\0':
        raise SystemExit('not a RetroArch database')
    i = 16
    while i < len(data):
        record, i = msgpack(data, i)
        if not isinstance(record, dict):
            break
        serial = record.get('serial', '')
        if isinstance(serial, bytes):
            serial = serial.decode('ascii', 'replace')
        yield record.get('name', ''), serial


def releases(entries):
    seen = set()
    for name, serial in entries:
        code = serial.strip().upper()
        code = re.sub(r'^(?:NTR|TWL)-([A-Z0-9]{4})(?:-[A-Z]+)?$', r'\1', code)
        if not CODE.match(code) or SKIP.search(name) or code == 'NTRJ':
            continue
        for region in regions_of(name) or ['Other']:
            key = (code, region, name)
            if key not in seen:
                seen.add(key)
                yield key


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('source', type=Path, help='"Nintendo - Nintendo DS.dat" or .rdb')
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    data = args.source.read_bytes()
    entries = from_rdb(data) if data[:8] == b'RARCHDB\0' else from_dat(data.decode('utf-8'))
    rows = sorted(releases(entries), key=lambda r: (r[2].lower(), r[1], r[0]))
    if len(rows) < 3000:
        raise SystemExit(f'only {len(rows)} releases in {args.source}; is it the Nintendo DS list?')
    args.output.write_text(HEADER + ''.join(f'{c}\t{r}\t{n}\n' for c, r, n in rows), encoding='utf-8')
    print(f'{len(rows)} releases in {args.output}')


if __name__ == '__main__':
    main()
