#!/bin/bash
# sim/gpu3d/tsp2/run.sh BUILD [CLOCKS [POLYGONS]]   G3D_TSP's second bit (TSP2), unit by unit, against the same unit without it: the lighting unit
# (light.sv), the finish unit (fin_pair.sv under gxfin_unit's tb.cpp). Each with its planted bug, which must be seen. The GX port: sim/ds/gx_port/run.sh
# with OLD_ON=1 TSP2=1. The engine: eng_eq.sh. One Verilator build at a time (tools/verilator-locked).
set -u; cd "$(dirname "$0")/../../.." || exit 1; B=$(realpath -m "${1:?build folder}") N=${2:-3000000} P=${3:-1000000}; mkdir -p "$B"; rc=0
V="nice -n 10 /home/user/Git/NDS_Pocket/tools/verilator-locked -j 4 -O3 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-lint -Wno-style --assert"
for m in "" GXL2_NRF_MUT; do
    $V --binary --timing ${m:+-D$m} --top-module tb -Mdir "$B/l" --prefix Vtb rtl/gpu3d/gpu3d_ram.sv rtl/gpu3d/gpu3d_gxlight.sv sim/gpu3d/tsp2/light.sv > "$B/l$m.log" 2>&1 || { grep -m5 rror "$B/l$m.log"; exit 1; }
    nice -n 10 "$B/l/Vtb" +cycles=$N +verilator+error+limit+100000 > "$B/l$m.txt" 2>&1; e=$(grep -ac '%Error' "$B/l$m.txt"); x=$(grep -a '^LIGHT2' "$B/l$m.txt")
    if [ -z "$m" ]; then case "$x $e" in "LIGHT2 SAME"*" 0") ;; *) rc=1; x="FAIL $x";; esac; else case "$x" in "LIGHT2 DIFF"*) x="caught: $x";; *) rc=1; x="NOT CAUGHT $x";; esac; fi
    echo "light $m: $x; $e errors"; rm -rf "${B:?}/l"; done
for m in "" GXFIN_FSTQ_MUT; do
    $V --cc --exe --build --x-assign fast --x-initial fast ${m:+-D$m} -GFDIV=1 -CFLAGS -DFD=1 --top-module fin_pair --prefix Vgpu3d_gxfin -CFLAGS -O3 -Mdir "$B/f" rtl/gpu3d/gpu3d_ram.sv rtl/gpu3d/gpu3d_gxfin.sv \
        sim/gpu3d/tsp2/fin_pair.sv "$PWD/sim/gpu3d/gxfin_unit/tb.cpp" > "$B/f$m.log" 2>&1 || { grep -m5 rror "$B/f$m.log"; exit 1; }
    nice -n 10 "$B/f/Vgpu3d_gxfin" "$P" 1 > "$B/f$m.txt" 2>&1; x=$?; e=$(grep -ac '%Error' "$B/f$m.txt")
    if [ -z "$m" ]; then [ $x = 0 ] && [ "$e" = 0 ] || rc=1; echo "finish: rc $x, $e errors: $(tail -2 "$B/f.txt" | tr '\n' ' ' | cut -c1-250)"
    elif [ $x != 0 ] || [ "$e" != 0 ]; then echo "finish $m: caught ($(grep -am1 -i error "$B/f$m.txt" | cut -c1-140))"; else rc=1; echo "finish $m: NOT CAUGHT"; fi; rm -rf "${B:?}/f"; done
[ $rc = 0 ] && echo "TSP2 UNITS PASS" || echo "TSP2 UNITS FAIL"; exit $rc
