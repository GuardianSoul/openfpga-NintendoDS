#!/bin/bash
# DMA_DS 999: the ARM7's DMA within main RAM at the DS's pace (bit 2) together with addresses that count down (512), sys_dma as in the card.
# a7_*: that DMA with the ARM9 beside it, and an HBlank DMA of the ARM9, up and down, breaking in, EXMEMCNT bit 15 both ways. Then every route
# (down.sh) with bit 2 on. sim/ds/dma_engine/ds999.sh [OUT]
set -uo pipefail; cd "$(dirname "$0")/../../.."; D=${1:-build/dma-999}; rc=0
export IOF=5 PMM=36 PACE=95 PCR=24 VRP=7 PAIR=1 WG=1 A9WG=15 BLK=63 GLC=66 TMQ=3 B16=1 PGX=33 OUT=$D SC=1 DA7=3
for c in "a487 0 -" "a999 1 -" "a_run 1 DMA_RUN_MUT" "a_p7 1 FAB_P7_MUT"; do set -- $c; m=$3; [ $m = - ] && m=
  A7TEST=1 RUN=$2 bash sim/ds/dma_engine/run.sh $1 1 1 $m > /dev/null; L=$D/$1/run.log; e=$(grep -cE "MISMATCH|fatal|%Error|ERROR:" $L); ok=$(grep -c "A7TEST card" $L)
  echo "== $1: $e errors"; grep "A7TEST card\|beside it: its first" $L; grep -m2 -E "MISMATCH|ERROR:" $L
  [ $ok = 1 ] || rc=1; case $1 in a_run) [ $e -gt 0 ] || rc=1;; a_p7) echo "   (FAB_P7_MUT: for information)";; *) [ $e = 0 ] || rc=1;; esac; done
[ -n "${A7ONLY:-}" ] || bash sim/ds/dma_engine/down.sh $D || rc=1
[ $rc = 0 ] && echo "DS999 PASS" || echo "DS999 FAIL"; exit $rc
