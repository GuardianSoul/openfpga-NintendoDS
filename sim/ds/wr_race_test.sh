#!/bin/bash
# wr_race_test.sh [BUILD_DIR]: two write races of the display (2026-12-27, the check of the whole core): tb_dstat (a DISPSTAT write in the
# clock the raster changes a flag) and tb_vram_vis (a 2D cache filled past a queued VRAM write), each beside its mutant, which must fail
B=${1:-build/wr_race}; V=${VERILATOR:-build/tools/oss-cad-suite/bin/verilator}; mkdir -p $B; fail=0
G="rtl/gpu2d/gpu2d_pkg.sv rtl/ds/nds_ram.sv rtl/gpu2d/gpu2d_ram.sv rtl/gpu2d/gpu2d_cache.sv rtl/gpu2d/gpu2d_bg.sv rtl/gpu2d/gpu2d_obj.sv rtl/gpu2d/gpu2d.sv"
W="-Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN"
one() {   # NAME TOP WANT DEFINE FILES...
    local n=$1 t=$2 w=$3 d=$4; shift 4
    $V --binary --timing -O2 -j 3 $W $d --top-module $t --Mdir $B/$n "$@" sim/ds/$t.sv > $B/$n.log 2>&1 || { echo "$n: build failed"; grep -m5 '%Error' $B/$n.log; return 1; }
    for s in 1 2; do timeout 100 $B/$n/V$t +seed=$s +rounds=6000 > $B/$n.$s.out 2>&1; r=$(grep -oE '^(PASS|FAIL).*' $B/$n.$s.out | tail -1); echo "$n seed $s: ${r:-no result} (wanted $w)"; [[ $r == $w* ]] || return 1; done
}
one dstat tb_dstat PASS "" $G rtl/ds/nds_disp_refs.sv rtl/ds/nds_disp.sv & a=$!
one dstat_mut tb_dstat FAIL +define+DISP_DSTAT_MUT $G rtl/ds/nds_disp_refs.sv rtl/ds/nds_disp.sv & b=$!
wait $a || fail=1; wait $b || fail=1
one vis tb_vram_vis PASS "" $G rtl/ds/nds_vram.sv & a=$!
one vis_mut tb_vram_vis FAIL +define+G2D_VIS_MUT $G rtl/ds/nds_vram.sv & b=$!
wait $a || fail=1; wait $b || fail=1
[ $fail = 0 ] && echo "wr_race_test: PASS" || { echo "wr_race_test: FAIL"; exit 1; }
