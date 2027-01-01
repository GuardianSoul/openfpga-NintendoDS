#!/bin/bash
# sys_dma RST: on must pass; off (the old rest) and the planted bug must fail
set -uo pipefail; cd "$(dirname "$0")/../../.."; bad=0
S="rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/ds/nds_ram.sv rtl/sys/sys_ram.sv rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv rtl/sys/sys_dma.sv sim/sys/dma_rst/tb.sv"
for c in "on 1 PASS" "off 0 FAIL" "mut 1 FAIL +define+DMA_RST_MUT"; do set -- $c; O=build/dma-rst/$1; rm -rf $O; mkdir -p $O
  nice -n 10 tools/verilator-locked --binary --timing --assert -j 4 -CFLAGS -O1 -Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN --top-module tb_dma_rst -GRST=$2 ${4:-} --Mdir $O $S > $O/build.log 2>&1 || { grep -m5 %Error $O/build.log; exit 2; }
  nice -n 10 $O/Vtb_dma_rst > $O/run.log 2>&1; grep -E "MISMATCH|CHECK" $O/run.log | tail -2; v=$(grep -o "DMA_RST .*" $O/run.log); echo "== $1 $v"; [ "$v" = "DMA_RST $3" ] || bad=1; rm -rf $O; done
[ $bad = 0 ] && echo "ALL AS EXPECTED" || { echo "NOT AS EXPECTED"; exit 1; }
