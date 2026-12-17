#!/usr/bin/env python3
"""check_gxwords.py DIR : gxwords v1 results (sw/hwref/gxwords, docs/hw-reference.md "gxwords") checked and read.

Completeness: every case has a row without a timeout and a start/done pair in the journal (exit 1 otherwise).
Input check: the drain per word must be MTX_IDENTITY's engine time times the entries a word (id2 twice id1, id3 three
times, id4 four times, alt14 2.5 times, within 10 %), so the DS made the entries the case names.
Reading: DMA cycles per word (8 -> 40 words, and 8 -> 24 as the linearity check), against R130's points (1 entry
2.08, 4 entries 5.00) and GX_EFLOOR's floors (4 / 5 / 8 / 10 clk_sys = 2.0 / 2.5 / 4.0 / 5.0 system cycles)."""
import csv
import sys
from pathlib import Path

CASES = ['nop1', 'id1', 'id2', 'id3', 'id4', 'alt14']
EFLOOR = {2: 2.0, 4: 2.5, 6: 4.0, 8: 5.0, 5: (2.0 + 5.0) / 2}   # entries x2 -> system cycles a word
R130 = {'nop1': 2.08, 'id4': 5.00}

d = Path(sys.argv[1])
bad = []
rows = {}
with open(d / 'gxwords.csv') as f:
    for r in csv.DictReader(f):
        rows[r['case']] = r            # a later launch's row replaces an earlier one
jr = (d / 'gxwords_v1_steps.txt').read_text().split('\n') if (d / 'gxwords_v1_steps.txt').exists() else []
for c in CASES:
    if c not in rows:
        bad.append(f'{c}: no row')
    elif rows[c]['timeout'] != '0':
        bad.append(f'{c}: timeout')
    if f'start {c}' not in jr or f'done {c}' not in jr:
        bad.append(f'{c}: journal has no start/done pair')
print(f'{"case":6s} {"entries":>7s} {"DMA/word":>9s} {"8->24":>6s} {"R130":>5s} {"EFLOOR":>7s} {"drain/word":>10s} {"drain/entry":>11s}')
per_entry = None
if 'id1' in rows and rows['id1']['timeout'] == '0':
    per_entry = int(rows['id1']['drain_x100_8_40']) / 100
for c in CASES:
    r = rows.get(c)
    if not r or r['timeout'] != '0':
        continue
    e2 = int(r['entries_x2'])
    dma = int(r['dma_x100_8_40']) / 100
    lin = int(r['dma_x100_8_24']) / 100
    dr = int(r['drain_x100_8_40']) / 100
    dre = dr / (e2 / 2)
    ref = f'{R130[c]:.2f}' if c in R130 else ''
    print(f'{c:6s} {e2 / 2:7.1f} {dma:9.2f} {lin:6.2f} {ref:>5s} {EFLOOR[e2]:7.2f} {dr:10.2f} {dre:11.2f}')
    if abs(lin - dma) > 0.25:
        bad.append(f'{c}: 8->24 ({lin:.2f}) and 8->40 ({dma:.2f}) differ: not linear')
    if c != 'nop1' and per_entry and abs(dre / per_entry - 1) > 0.10:
        bad.append(f'{c}: drain {dre:.2f} an entry against id1 {per_entry:.2f}: the entries are not as named')
for b in bad:
    print('BAD', b)
print('COMPLETE' if not bad else f'{len(bad)} problem(s)')
sys.exit(1 if bad else 0)
