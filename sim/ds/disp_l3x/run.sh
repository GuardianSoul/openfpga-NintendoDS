#!/bin/bash
# nds_l3d_xscroll LN behind the real nds_disp (tb.sv); then LN 0 (the scroll as written, 0.6.0 so far) and the planted bug, which must fail
set -uo pipefail; cd "$(dirname "$0")/../../.."; bad=0
one() { local t=$1 ln=$2 want=$3 m=${4:-} O=build/disp-l3x/$1 v; rm -rf "$O"; mkdir -p "$O"
  nice -n 10 tools/verilator-locked --binary --timing --assert -j 8 -O3 -Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN --top-module tb_disp_l3x -GLN="$ln" ${m:++define+$m} --Mdir "$O/obj" \
    rtl/gpu2d/gpu2d_pkg.sv rtl/ds/nds_ram.sv rtl/gpu2d/gpu2d_ram.sv rtl/gpu2d/gpu2d_cache.sv rtl/gpu2d/gpu2d_bg.sv rtl/gpu2d/gpu2d_obj.sv rtl/gpu2d/gpu2d.sv rtl/ds/nds_disp_refs.sv rtl/ds/nds_disp.sv \
    rtl/ds/nds_l3d_xscroll.sv sim/ds/disp_l3x/tb.sv > "$O/build.log" 2>&1 || { grep -m5 %Error "$O/build.log"; echo "== $t BUILD FAILED"; bad=1; return; }
  nice -n 10 "$O/obj/Vtb_disp_l3x" > "$O/run.log" 2>&1; grep -E "CHECK|MISMATCH|NOT EX" "$O/run.log" | tail -2 | cut -c1-330
  if grep -q "DISP_L3X PASS" "$O/run.log"; then v=PASS; elif grep -q MISMATCH "$O/run.log" && ! grep -q "NOT EX" "$O/run.log"; then v=FAIL; else v=BROKEN; fi
  echo "== $t $v"; [ "$v" = "$want" ] || bad=1; rm -rf "$O/obj"; }
one on 1 PASS; one off 0 FAIL; one m_live 1 FAIL L3X_MUT
[ $bad = 0 ] && echo "ALL AS EXPECTED" || { echo "NOT AS EXPECTED"; exit 1; }
