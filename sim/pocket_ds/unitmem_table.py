#!/usr/bin/env python3
"""unitmem_table.py LOG [LOG2 ...]: unitmem's rows in tb_ds_pocket logs beside the DS's (hwref memtime, sw/tests/unitmem/arm9.c),
in DS system cycles, with core / DS. A log without the ROM's finished result block is refused."""
import re, sys
DS = [('LDRDTCM', 54), ('LDM8DTCM', 416), ('STM8DTCM', 416), ('LDRITCM', 104), ('LDRHIT', 54), ('LDM8HIT', 416), ('STRHIT', 103), ('STM8HIT', 419),
      ('LDRMISS', 2300), ('STRMISS', 900), ('LDRUNC', 903), ('STRUNC', 900), ('LDM8UNC', 2313), ('LDRVRAM', 503), ('STRVRAM', 503), ('STRHVRAM', 403),
      ('LDRPAL', 571), ('STRPAL', 570), ('LDROAM', 403), ('LDRIO', 403), ('STRIO', 403), ('STRLDR', 3300), ('IFWARM', 208), ('IFCOLD', 288),
      ('DMAMM', 1800), ('DMAMV', 315), ('DMAVM', 408), ('DMAMPAL', 320), ('DMAMIO', 207), ('DMAGXP', 208), ('DMAGXF', 500)]
C = []
for f in sys.argv[1:]:
    t = open(f, errors='replace').read()
    if not re.search(r'result: magic 52545344 checks 32 .*done 1\b', t): sys.exit(f'{f}: no finished unitmem result block')
    v = {int(a): int(b) for a, b in re.findall(r'^value (\d+) (\d+)', t, re.M)}
    if v.get(31) != 0: sys.exit(f'{f}: DMA timeouts {v.get(31)}')
    C.append(v)
print('| row | DS | ' + ' | '.join(f.split('/')[-1][:-4] + ' | x DS' for f in sys.argv[1:]) + ' |\n|---' * 1 + '|---' + '|---|---' * len(C) + '|')
for i, (n, d) in enumerate(DS):
    print(f'| {n} | {d / 100:.2f} | ' + ' | '.join(f'{v[i] / 100:.2f} | {v[i] / d:.2f}{" slower" if v[i] > d * 1.02 else ""}' for v in C) + ' |')
