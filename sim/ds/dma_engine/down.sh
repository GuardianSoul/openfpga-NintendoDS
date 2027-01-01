#!/bin/bash
# DMA_DS 512 (sys_dma RUN, nds_fabric DMA_RUN): addresses in main RAM that count down or stand still, with the card's settings of sys_dma, nds_fabric and
# nds_vram. Without it every old route's time and traffic are as before; with it the down and fixed routes are within 5 % of the DS and all others the same; two planted bugs show.
# sim/ds/dma_engine/down.sh [OUT]
set -uo pipefail; cd "$(dirname "$0")/../../.."; D=${1:-build/dma-down}; rc=0
export IOF=5 PMM=36 PACE=95 PCR=24 VRP=7 PAIR=1 WG=1 A9WG=15 BLK=63 GLC=66 TMQ=3 B16=1 PGX=33 OUT=$D
[ -n "${JUDGE:-}" ] || { RUN=0 bash sim/ds/dma_engine/run.sh off 1 1 > "/dev/null"; RUN=1 bash sim/ds/dma_engine/run.sh on 1 1 > /dev/null
RUN=1 bash sim/ds/dma_engine/run.sh m_sys 1 1 DMA_RUN_MUT > /dev/null; RUN=1 bash sim/ds/dma_engine/run.sh m_fab 1 1 FAB_RUN_MUT > /dev/null; }   # JUDGE=1: only the logs in OUT
python3 - "$D" <<'P' || rc=1
import re, sys
D = sys.argv[1]
def rd(t):
    o, n, e = {}, 0, 0
    for l in open(f'{D}/{t}/run.log'):
        m = re.match(r'(ROUTE|CHECK) (\S+)\s+(\d+)-bit n=\s*(\d+)(?:\s+bench\s+(\d+)\s+DS\s+(\d+))?.*errors (\d+)  trace (\w+)', l)
        if m:
            n += 1; o[n, m[2], int(m[3])] = (int(m[5] or 0), int(m[6] or 0), m[8]); e += int(m[7])
        if re.search('MISMATCH|fatal|%Error|ERROR:', l): e += 1
    return o, e
new = lambda k: re.match(r'down_|vram_to_main_|io_to_main_', k[1])
def judge(o, e, ref):
    far = [k for k in o if new(k) and abs(o[k][0] / o[k][1] - 1) > .05]; moved = [k for k in o if not new(k) and o[k][0] != ref[k][0]]
    return far, moved, e
a, ea = rd('off'); b, eb = rd('on')
print('cycles a unit: DS, off, on')
for k in b:
    if new(k): print(f'  {k[1]:18} {k[2]:2} {b[k][1]/100:6.2f} {a[k][0]/100:6.2f} {b[k][0]/100:6.2f}')
far, moved, _ = judge(b, eb, a); bad = 0
print(f'off: {len(a)} runs, {ea} errors; on: {len(b)} runs, {eb} errors, {len(far)} down/fixed routes over 5 % off, {len(moved)} other routes with another time {moved[:4]}')
bad |= len(a) < 60 or ea or eb or bool(far) or bool(moved) or len(a) != len(b)
for m in ('m_sys', 'm_fab'):
    o, e = rd(m); f, v, _ = judge(o, e, a); c = bool(f or v or e); bad |= not c or not o; print(f'{m}: {len(o)} runs, {len(f)} off, {len(v)} moved: {"caught" if c and o else "MISSED"}')
sys.exit(1 if bad else 0)
P
[ $rc = 0 ] && echo "DOWN PASS" || echo "DOWN FAIL"; exit $rc
