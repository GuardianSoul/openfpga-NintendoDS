#!/usr/bin/env python3
"""Prepare the final GX burst exactly as hwref gxburst v1 (af835f395).

Keeps the original GXB untouched. The binary is private game command data;
only its manifest belongs in published evidence. This prepares input, not
a DMA model or a core-versus-DS timing measurement. Replay the original
warmups and qualify the DMA feeding and completion endpoints separately.
"""
import argparse
import csv
import hashlib
import json
from pathlib import Path
import struct

from mkreplay import scan


def params(cmd):
    if cmd in (0x11, 0x15, 0x41):
        return 0
    if cmd in (0x16, 0x18):
        return 16
    if cmd in (0x17, 0x19):
        return 12
    if cmd == 0x1A:
        return 9
    if cmd in (0x1B, 0x1C):
        return 3
    if cmd == 0x23:
        return 2
    return 32 if cmd == 0x34 else 1


def valid(cmd):
    # gxp_valid_cmd, excluding SWAP and BOX/POS/VEC_TEST as gxburst v1 does.
    return (0x10 <= cmd <= 0x1C or 0x20 <= cmd <= 0x2B
            or 0x30 <= cmd <= 0x34 or cmd in (0x40, 0x41, 0x60))


def prepare(raw):
    if raw[:8] != b'NDSGX001':
        raise ValueError('Not a census GXB')
    records, flushes = scan(raw)
    if len(flushes) < 2:
        raise ValueError('Expected retained warmup flushes and a final target')
    start = flushes[-2]['rec'] + 1
    entries = [(raw[a + 1], struct.unpack_from('<I', raw, a + 2)[0])
               for kind, a, _ in records[start:flushes[-1]['rec'] + 1]
               if kind == 'C']
    commands, count, index = [], 0, 0
    while index < len(entries):
        cmd, _ = entries[index]
        if not valid(cmd):
            index += 1
            continue
        nargs = params(cmd)
        take = max(1, nargs)
        group = entries[index:index + take]
        if len(group) != take or any(c != cmd for c, _ in group):
            raise ValueError(f'Incomplete command {cmd:02x} at target entry {index}')
        commands.append((cmd, [v for _, v in group[:nargs]]))
        count += take
        index += take
    words = []
    for index in range(0, len(commands), 4):
        group = commands[index:index + 4]
        words.append(sum(cmd << (8 * lane) for lane, (cmd, _) in enumerate(group)))
        for _, values in group:
            words.extend(values)
    packed = struct.pack('<' + 'I' * len(words), *words)
    return packed, {'commands': len(commands), 'words': len(words), 'entries': count,
                    'target_frame': flushes[-1]['frame'], 'warmup_flushes': len(flushes) - 1}


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('input', type=Path)
    ap.add_argument('output', type=Path)
    ap.add_argument('--expect-csv', type=Path, help='Retained gxburst.csv; counts must match')
    args = ap.parse_args()
    raw = args.input.read_bytes()
    packed, result = prepare(raw)
    if args.expect_csv:
        with args.expect_csv.open() as handle:
            rows = [r for r in csv.DictReader(handle) if r['file'] == args.input.name]
        if len(rows) != 1:
            raise ValueError('Capture must have exactly one row for the input filename')
        for key in ('commands', 'words', 'entries'):
            if result[key] != int(rows[0][key]):
                raise ValueError(f'Capture {key} mismatch: {result[key]} vs {rows[0][key]}')
        result['capture_row'] = rows[0]
    result.update(input_sha256=hashlib.sha256(raw).hexdigest(),
                  packed_sha256=hashlib.sha256(packed).hexdigest(),
                  packing_reference='af835f395:sw/hwref/gxburst/main.c',
                  scope='Input preparation only; no DMA, timing or DS-speed qualification')
    args.output.write_bytes(packed)
    args.output.with_suffix(args.output.suffix + '.json').write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps(result, sort_keys=True))


if __name__ == '__main__':
    main()
