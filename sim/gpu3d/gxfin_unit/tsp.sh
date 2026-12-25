#!/bin/bash
# tsp.sh BUILD [POLYGONS [SEED]]: gpu3d_gxfin with TSP beside the one without it (tsp_pair.sv) on tb.cpp's random streams, plain and with the engine's
# divisions on its rows; then its planted bug, which must be caught
set -u; cd "$(dirname "$0")/../../.." || exit 1; B=$(realpath -m "$1") N=${2:-1000000} S=${3:-1}; mkdir -p "$B"; r=0
b() { rm -rf "${B:?}/$1"; nice -n 10 tools/verilator-locked -j 4 --cc --exe --build --assert -O3 --x-assign fast --x-initial fast -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL \
      --top-module tsp_pair --prefix Vgpu3d_gxfin -CFLAGS -O3 $2 -Mdir "$B/$1" rtl/gpu3d/gpu3d_ram.sv rtl/gpu3d/gpu3d_gxfin.sv sim/gpu3d/gxfin_unit/tsp_pair.sv "$PWD/sim/gpu3d/gxfin_unit/tb.cpp" > "$B/$1.log" 2>&1 || { echo "$1: build failed"; grep -m5 -i error "$B/$1.log"; exit 1; }; }
D1="-GFDIV=1 -CFLAGS -DFD=1" D2="-GFDIV=1 -GDV0=1 -CFLAGS -DFD=2"
run() { nice -n 10 "$B/$1/Vgpu3d_gxfin" "$N" "$S" > "$B/$1.txt" 2>&1; }
b dv "$D1"; run dv; x=$?; echo "dv: rc $x $(tail -2 "$B/dv.txt" | tr '\n' ' ' | cut -c1-300)"; [ $x = 0 ] && ! grep -q '%Error' "$B/dv.txt" || r=1
[ -n "${QUICK:-}" ] || { b dv0 "$D2"; run dv0; x=$?; echo "dv0: rc $x $(tail -2 "$B/dv0.txt" | tr '\n' ' ' | cut -c1-300)"; [ $x = 0 ] && ! grep -q '%Error' "$B/dv0.txt" || r=1; }
for m in TSPW; do b $m "$D1 -DGXFIN_${m}_MUT"; if run $m; then echo "$m: NOT CAUGHT"; r=1; else echo "$m: caught ($(grep -m1 -i error "$B/$m.txt" | cut -c1-160))"; fi; done
[ $r = 0 ] && echo "TSP PASS" || echo "TSP FAIL"; exit $r
