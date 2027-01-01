#!/bin/bash
# slot.sh: tb_slot.sv (nds_vslot on the display's registers against one with its own), and its planted bug, which must fail
cd "$(dirname "$0")/../../.."; B=build/vram_slot; V=${VERILATOR:-build/tools/oss-cad-suite/bin/verilator}; mkdir -p $B; fail=0
G="rtl/gpu2d/gpu2d_pkg.sv rtl/ds/nds_ram.sv rtl/gpu2d/gpu2d_ram.sv rtl/gpu2d/gpu2d_cache.sv rtl/gpu2d/gpu2d_bg.sv rtl/gpu2d/gpu2d_obj.sv rtl/gpu2d/gpu2d.sv rtl/ds/nds_disp_refs.sv rtl/ds/nds_disp.sv rtl/ds/nds_vslot.sv"
for m in "" VSLOT_TB_MUT; do
  n=slot$m
  $V --binary --timing -O2 -j 6 -Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN ${m:+-D$m} --top-module tb_slot --Mdir $B/$n $G sim/ds/vram_pace/tb_slot.sv > $B/$n.log 2>&1 || { grep -m5 %Error $B/$n.log; exit 1; }
  r=$(timeout 600 $B/$n/Vtb_slot | grep -E "^(PASS|FAIL|BAD)" | tail -2); echo "$n: $r"; case "$m:$r" in :*PASS*|?*:*FAIL*) ;; *) fail=1;; esac
done
rm -rf $B; exit $fail
