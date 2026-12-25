#!/bin/bash
# sim/gpu3d/front_eq/run.sh [CYCLES] [SEEDS]   gpu3d_gxfront SRCH1 against the module without it (tb.sv); then two words in neighboring
# clocks, which nds_gpu3d never brings (the limit of the form without SRCH1); the engine turned off while a word is staged; then the
# planted bugs, each to be caught. VERILATOR: a wrapper that takes the build lock
cd "$(dirname "$0")/../../.." || exit 1
V=${VERILATOR:-/home/user/Git/NDS_Pocket/tools/verilator-locked}; C=${1:-3000000}; N=${2:-6}; O=build/front-eq; mkdir -p $O
b() {   # b NAME ARGS...
  local n=$1; shift
  $V --binary --timing --assert -j 4 -O2 -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-PINMISSING --timescale 1ns/1ps "$@" --top-module tb_front_eq -Mdir $O/$n \
    rtl/gpu3d/gpu3d_gxu_pkg.sv rtl/gpu3d/gpu3d_ram.sv rtl/ds/nds_ram.sv rtl/gpu3d/gpu3d_gxfront.sv sim/gpu3d/front_eq/tb.sv > $O/$n.log 2>&1 || { grep -m5 "%Error" $O/$n.log; exit 1; }
}
r() { nice -n 10 $O/$1/Vtb_front_eq +cycles=$2 +seed=$3 ${5:-} 2>&1 | grep -E "front_eq|different:|rror" | grep -v "Verilog .stop" | grep -v "${6:-no such line}" | head -${4:-6} | cut -c1-420; }
fail=0; ck() { echo "$1"; case "$1" in *EQUIVALENT*) ;; *) fail=1 ;; esac; case "$1" in *rror*|*DIFFERENT*) fail=1 ;; esac; }
for e in 10 9; do b e$e -GEAW=$e; for s in $(seq 1 $N); do ck "$(r e$e $C $s)"; done; done
echo "== POWCNT1 turns the engine off while a word is staged"; b off -GOFF=1; for s in 1 2 3; do ck "$(r off $C $s 6 +verilator+error+limit+2000000000 "word changed while staged")"; done   # (the port lets go of the staged word there, in both versions)
echo "== two words in neighboring clocks (nds_gpu3d never): a difference or a message is expected"; b d1 -GMIND=1; r d1 300000 1 3
for m in GXFRONT_S1_ZERO_MUT GXFRONT_S1_LAST_MUT GXFRONT_S1_FULL_MUT GXFRONT_S1_CNT_MUT; do echo "== $m"; b $m -D$m; r $m 300000 1 2; done
rm -rf ${O:?}/e10 ${O:?}/e9 ${O:?}/d1 ${O:?}/off ${O:?}/GXFRONT_*; echo "rc $fail"; exit $fail
