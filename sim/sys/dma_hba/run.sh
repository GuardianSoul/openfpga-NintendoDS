#!/bin/bash
# sys_dma HBA alone (tb.sv) and behind the real nds_disp (tb_disp.sv), then the planted bugs, which must fail
set -uo pipefail; cd "$(dirname "$0")/../../.."; bad=0
S="rtl/gpu2d/gpu2d_pkg.sv rtl/ds/nds_ram.sv rtl/gpu2d/gpu2d_ram.sv rtl/sys/sys_ram.sv rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv rtl/sys/sys_dma.sv"
D="rtl/gpu2d/gpu2d_cache.sv rtl/gpu2d/gpu2d_bg.sv rtl/gpu2d/gpu2d_obj.sv rtl/gpu2d/gpu2d.sv rtl/ds/nds_disp_refs.sv rtl/ds/nds_disp.sv"
one() { local t=$1 top=$2 f=$3 h=$4 m=${5:-} O=build/dma-hba/$1 v; rm -rf "$O"; mkdir -p "$O"
  nice -n 10 tools/verilator-locked --binary --timing --assert -j 8 -CFLAGS -O1 -Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN --top-module "$top" -GHBA="$h" ${m:++define+$m} --Mdir "$O/obj" $S $f > "$O/build.log" 2>&1 || { grep -m5 %Error "$O/build.log"; echo "== $t BUILD FAILED"; bad=1; return; }
  nice -n 10 "$O/obj/V$top" > "$O/run.log" 2>&1; grep -E "CHECK|MISMATCH|NOT EX|pulse at|without" "$O/run.log" | tail -2 | cut -c1-330
  if grep -q "_\(HBA\|DMA\) PASS" "$O/run.log"; then v=PASS; elif grep -q "MISMATCH" "$O/run.log" && grep -q CHECK "$O/run.log"; then v=FAIL; else v=BROKEN; fi
  echo "== $t $v"; [ "$v" = "$([ -z "$m" ] && echo PASS || echo FAIL)" ] || bad=1; rm -rf "$O/obj"; }
A="tb_dma_hba sim/sys/dma_hba/tb.sv"; [ -n "${DISP_ONLY:-}" ] || { one off $A 0; one on $A 1; one m_late $A 1 DMA_HBA_MUT; one m_all $A 1 DMA_HBA_ALL_MUT; }
B() { one "$1" tb_disp_dma "$D sim/sys/dma_hba/tb_disp.sv" 1 ${2:-}; }; B disp_on; B disp_m_late DMA_HBA_MUT; B disp_m_all DMA_HBA_ALL_MUT
[ $bad = 0 ] && echo "ALL AS EXPECTED" || { echo "NOT AS EXPECTED"; exit 1; }
