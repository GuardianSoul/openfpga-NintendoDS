#!/bin/bash
# sim/gpu3d/lane32_eq/run.sh BUILD [CLOCKS]: gpu3d_lane32 against the scalar MAC and a 64-bit accumulator (tb.sv), then the planted bugs, which must differ
set -e
R=$(cd "$(dirname "$0")/../../.." && pwd); B=${1:?build folder}; N=${2:-4000000}; mkdir -p "$B"; r=0
export PATH=build/tools/oss-cad-suite/bin:$PATH
cat > "$B/main.cpp" <<'X'
#include "Vtb.h"
#include "verilated.h"
int main(int c, char **v) { VerilatedContext x; x.commandArgs(c, v); Vtb t{&x}; t.clk = 0; while (!x.gotFinish()) { t.clk = !t.clk; t.eval(); } t.final(); }
X
for m in ok LANE32_WH_MUT LANE32_VH_MUT LANE32_XS_MUT; do
  d=""; [ $m = ok ] || d="+define+$m"
  nice -n 10 "$R/tools/verilator-locked" --cc --exe --build -j 4 -O3 -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-BLKSEQ -Wno-DECLFILENAME --top-module tb $d -Mdir "$B/$m" "$R/rtl/gpu3d/gpu3d_ram.sv" "$R/sim/gpu3d/lane32_eq/tb.sv" "$(cd "$B" && pwd)/main.cpp" > "$B/$m.log" 2>&1 || { grep -m5 "rror" "$B/$m.log"; exit 1; }
  o=$(nice -n 10 "$B/$m/Vtb" +n=$N | grep '^lane32: ' | tail -1); echo "$m: $o"
  case $m:$o in ok:*SAME) ;; ok:*) r=1;; *DIFFERENT) ;; *) r=1;; esac
done
[ $r = 0 ] && echo "PASS lane32: equal, 3 planted bugs caught" || echo "FAIL lane32"
exit $r
