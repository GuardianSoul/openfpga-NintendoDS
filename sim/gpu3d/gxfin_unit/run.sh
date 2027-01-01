#!/bin/bash
# run.sh BUILD [POLYGONS [SEED]]: gpu3d_gxfin alone against the DS's formulas on random streams (tb.cpp), without and with the engine's divisions
# on its rows (as the microcode and as the clip unit ask for them), then its planted bugs, each of which must be caught
set -u; cd "$(dirname "$0")/../../.." || exit 1; B=$1 N=${2:-2000000} S=${3:-1}; mkdir -p "$B"
b() { rm -rf "${B:?}/$1"; nice -n 10 tools/verilator-locked -j 4 --cc --exe --build --assert -O3 --x-assign fast --x-initial fast -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL \
      --top-module gpu3d_gxfin -CFLAGS -O3 $2 -Mdir "$(realpath "$B")/$1" rtl/gpu3d/gpu3d_ram.sv rtl/gpu3d/gpu3d_gxfin.sv "$PWD/sim/gpu3d/gxfin_unit/tb.cpp" > "$B/$1.log" 2>&1 || { echo "$1: build failed"; grep -m5 -i error "$B/$1.log"; exit 1; }; }
r=0; D1="-GFDIV=1 -CFLAGS -DFD=1" D2="-GFDIV=1 -GDV0=1 -CFLAGS -DFD=2"
Z="-GVTXZ=1 -CFLAGS -DVTXZ"
for c in ${CFGS-ok dv dv0 z zdv zdv0}; do case $c in ok) x="";; dv) x=$D1;; dv0) x=$D2;; z) x=$Z;; zdv) x="$D1 $Z";; *) x="$D2 $Z";; esac; b $c "$x"; echo "$c: $(nice -n 10 "$B/$c/Vgpu3d_gxfin" "$N" "$S" > "$B/$c.txt" 2>&1; echo $?) $(grep -v '^clock' "$B/$c.txt" | tail -2 | tr '\n' ' ')"; grep -q ": SAME" "$B/$c.txt" || { r=1; head -3 "$B/$c.txt"; }; done
for m in ${MUTS-JOB BANK HALF STALE PND HOLD P33 ZSGN WBZ RV T0 LA Y8 D1 FILL WRDS OWN RBZ QH SRZ ZT0 ZK}; do case $m in ZT0|ZK) x="$D1 $Z";; *) x=$D1;; esac; b $m "$x -DGXFIN_${m}_MUT"; nice -n 10 timeout 600 "$B/$m/Vgpu3d_gxfin" "$N" "$S" > "$B/$m.txt" 2>&1; x=$?
  if [ $x = 0 ]; then echo "$m: NOT CAUGHT"; r=1; else echo "$m: caught ($(grep -m1 "clock\|rror" "$B/$m.txt" | cut -c1-120))"; fi; done
exit $r
