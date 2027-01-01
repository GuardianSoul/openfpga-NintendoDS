#!/bin/bash
# sys_dma NXT, P7F, HBN: off, each alone, all, all with OPN 12; and the planted bugs, which must fail. run.sh [NAME ...]
set -uo pipefail; cd "$(dirname "$0")/../../.."; bad=0; want=" $* "
S="rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/ds/nds_ram.sv rtl/sys/sys_ram.sv rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv rtl/sys/sys_dma.sv sim/sys/dma_rules/tb.sv"
for c in "off 0 0 0 PASS" "nxt 1 0 0 PASS" "p7f 0 1 0 PASS" "hbn 0 0 1 PASS" "all 1 1 1 PASS" "opn 1 1 1 PASS OPN=12" "m_nxtk 1 1 1 FAIL DMA_NXTK_MUT" "m_fin 1 1 1 FAIL DMA_NXTF_MUT" "m_p7t 1 1 1 FAIL DMA_P7T_MUT" "m_p7h 1 1 1 FAIL DMA_P7H_MUT" "m_hbnv 1 1 1 FAIL DMA_HBNV_MUT" "m_hbnb 1 1 1 FAIL DMA_HBNB_MUT" "m_opnn 1 1 1 FAIL DMA_OPNN_MUT 12" "m_opnd 1 1 1 FAIL DMA_OPND_MUT 12"; do
  set -- $c; [ "$want" = "  " ] || [[ "$want" == *" $1 "* ]] || continue; O=build/dma-rules/$1; rm -rf $O; mkdir -p $O
  o=${7:-0}; d=${6:-}; [ "$d" != OPN=12 ] || { o=12; d=; }
  nice -n 10 tools/verilator-locked --binary --timing --assert -j 4 -CFLAGS -O1 -Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN --top-module tb_dma_rules -GNXT=$2 -GP7F=$3 -GHBN=$4 -GOPN=$o ${d:++define+$d} --Mdir $O $S > $O/build.log 2>&1 || { grep -m9 %Error $O/build.log; exit 2; }
  nice -n 10 $O/Vtb_dma_rules > $O/run.log 2>&1; echo "== $1"; [ $5 = PASS ] && grep ROW $O/run.log; grep -E "MISMATCH|WANTED|Error|^    *by" $O/run.log | head -${LINES_:-4}; grep -E "CHECK|NOT EX" $O/run.log
  v=$(grep -o "DMA_RULES .*" $O/run.log); echo "   $v"; [ "$v" = "DMA_RULES $5" ] || { bad=1; echo "   NOT AS EXPECTED"; }; rm -rf $O; done
[ $bad = 0 ] && echo "ALL AS EXPECTED" || { echo "NOT AS EXPECTED"; exit 1; }
