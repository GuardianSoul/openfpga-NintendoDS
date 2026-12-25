#!/bin/bash
# sys_dma HBM (tb.sv): HBM 0 and 1, then the planted bugs, which must fail
set -uo pipefail; cd "$(dirname "$0")/../../.."; bad=0
one() { local t=$1 h=$2 m=${3:-} O=build/dma-hbm/$1; rm -rf "$O"; mkdir -p "$O"
  nice -n 10 tools/verilator-locked --binary --timing --assert -j 4 -Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN --top-module tb_dma_hbm -GHBM="$h" ${m:++define+$m} --Mdir "$O/obj" \
    rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/ds/nds_ram.sv rtl/sys/sys_ram.sv rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv rtl/sys/sys_dma.sv sim/sys/dma_hbm/tb.sv > "$O/build.log" 2>&1 || { grep -m5 %Error "$O/build.log"; bad=1; return; }
  nice -n 10 "$O/obj/Vtb_dma_hbm" > "$O/run.log" 2>&1; grep -E "CHECK|MISMATCH|NOT EX" "$O/run.log" | tail -2 | cut -c1-260
  if grep -q "DMA_HBM PASS" "$O/run.log"; then r=PASS; else r=FAIL; fi; echo "== $t $r"; [ "$r" = "$([ -z "$m" ] && echo PASS || echo FAIL)" ] || bad=1; rm -rf "$O/obj"; }
one off 0; one on 1; one m_kind 1 DMA_HBM_MUT; one m_lr 1 DMA_HBM_LR_MUT
[ $bad = 0 ] && echo "ALL AS EXPECTED" || { echo "NOT AS EXPECTED"; exit 1; }
