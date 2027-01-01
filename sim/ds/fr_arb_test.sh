#!/bin/sh
# nds_fr_arb FQ (tb_fr_arb.sv): order and longest wait, and two that must fail: without FQ (the wait), a store too few (the order)
cd "$(dirname "$0")/../.."; V=${VERILATOR:-build/tools/oss-cad-suite/bin/verilator}; B=build/fr-arb; mkdir -p $B
go() { n=$1; shift; nice -n 10 $V --binary --timing -j 4 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-BLKSEQ -Wno-MULTIDRIVEN "$@" \
    --top-module tb_fr_arb --Mdir $B/$n rtl/ds/nds_fr_arb.sv sim/ds/tb_fr_arb.sv > $B/$n.log 2>&1 && $B/$n/Vtb_fr_arb | grep -E 'PASS|FAIL' | tail -1 > $B/$n.res || grep -m3 Error $B/$n.log > $B/$n.res; }
go hs & go nohs -GHS=0 & go off -GFQ=0 & go mut +define+FR_FQ_MUT & wait
for n in hs nohs off mut; do echo "$n: $(cat $B/$n.res)"; done
grep -q PASS $B/hs.res && grep -q PASS $B/nohs.res && grep -q FAIL $B/off.res && grep -q FAIL $B/mut.res && echo "fr_arb_test: PASS" || { echo "fr_arb_test: FAIL"; exit 1; }
