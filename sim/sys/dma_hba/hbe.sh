#!/bin/bash
# nds_disp HBE: 0 (must show early and lost starts), 1 (none), 1 with the planted bug (as 0). A copy is 128 units: +busy=1 about 800 clocks, 4 about 1,540
cd "$(dirname "$0")/../../.."; S="rtl/gpu2d/gpu2d_pkg.sv rtl/ds/nds_ram.sv rtl/gpu2d/gpu2d_ram.sv rtl/sys/sys_ram.sv rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv rtl/sys/sys_dma.sv"
D="rtl/gpu2d/gpu2d_cache.sv rtl/gpu2d/gpu2d_bg.sv rtl/gpu2d/gpu2d_obj.sv rtl/gpu2d/gpu2d.sv rtl/ds/nds_disp_refs.sv rtl/ds/nds_disp.sv"
for c in "off 0" "on 1" "mut 1 +define+HBE_MUT"; do set -- $c; O=build/hbe/$1; mkdir -p $O
  nice -n 10 tools/verilator-locked --binary --timing -j 4 -CFLAGS -O1 -Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN --top-module tb_hbe -GHBE=$2 $3 --Mdir $O $S $D sim/sys/dma_hba/tb_hbe.sv > $O/build.log 2>&1 || { grep -m5 %Error $O/build.log; exit 2; }
  echo "== $1"; for w in '600 +busy=1' '900 +busy=4' '1400 +busy=4'; do nice -n 10 $O/Vtb_hbe +slow=$w | grep -vE "^- |u_ar write" & done; wait; done
