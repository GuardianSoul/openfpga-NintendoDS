#!/usr/bin/env bash
# TSP_2D (docs: this folder's two timing fixes, same outputs on the same clock) against REF, each with its planted bug:
#   1. nds_io PWC: tb_pwc.sv        2. gpu2d_bg SZR: sim/ds/disp_eq.sh, nds_disp with its 2D engine cycle by cycle
set -uo pipefail; cd "$(dirname "$0")/../../.."; REF=${1:-739992825}; O=build/tsp_2d; V=$PWD/tools/verilator-locked; bad=0; mkdir -p $O
git show $REF:rtl/ds/nds_io.sv | sed -E 's/^module nds_io\b/module old_nds_io/' > $O/old_io.sv
for m in "" NDSIO_PWC_MUT; do
  nice -n 10 $V --binary --timing -j 8 -Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN --top-module tb_pwc ${m:++define+$m} --Mdir $O/io$m \
     rtl/ds/nds_ram.sv $O/old_io.sv rtl/ds/nds_io.sv sim/ds/tsp_2d/tb_pwc.sv > $O/io$m.log 2>&1 || { grep -m5 %Error $O/io$m.log; bad=1; continue; }
  nice -n 10 $O/io$m/Vtb_pwc > $O/io$m.txt 2>&1; echo "== io ${m:-on}: $(grep -E '^PWC|^PASS|^FAIL' $O/io$m.txt | tr '\n' ' ')"
  grep -q "^PASS" $O/io$m.txt && r=PASS || r=FAIL; [ $r = $([ -z "$m" ] && echo PASS || echo FAIL) ] || bad=1
done
rm -rf $O/src; mkdir -p $O/src/rtl; cp -r rtl/gpu2d rtl/ds $O/src/rtl/
sed -i -E 's/(parameter bit SZR +)= 0/\1= 1/' $O/src/rtl/gpu2d/gpu2d.sv $O/src/rtl/gpu2d/gpu2d_bg.sv $O/src/rtl/ds/nds_disp.sv
[ "$(grep -l 'parameter bit SZR *= 1' $O/src/rtl/gpu2d/*.sv $O/src/rtl/ds/nds_disp.sv | wc -l)" = 3 ] || { echo "SZR not switched on"; exit 1; }
echo "== disp, SZR 1"; EQ_J=8 nice -n 10 sh sim/ds/disp_eq.sh $V $O/disp $REF $O/src || bad=1
echo "== disp, planted bug"; EQ_J=8 EQ_CFGS=rel EQ_SEEDS=1 EQ_VDEF=+define+G2D_SZR_MUT nice -n 10 sh sim/ds/disp_eq.sh $V $O/dispm $REF $O/src && { echo "NOT CAUGHT"; bad=1; }
[ $bad = 0 ] && echo "ALL AS EXPECTED" || { echo "NOT AS EXPECTED"; exit 1; }
