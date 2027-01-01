#!/bin/bash
# run.sh BUILD_DIR: gpu3d_lane_st's synthesis branch against its simulation branch (tb.sv); wrong settings of the block must differ
cd "$(dirname "$0")/../../.." || exit 2
B=$1; mkdir -p $B; V=${VERILATOR:-verilator}; f=0
sed -n '/^module gpu3d_lane_st /,/^endmodule/p' rtl/gpu3d/gpu3d_fpass.sv > $B/m.sv; [ -s $B/m.sv ] || exit 2
sed 's/gpu3d_lane_st/lane_sim/' $B/m.sv > $B/sim.sv
t() { # NAME SED
  { echo '`define ALTERA_RESERVED_QIS'; sed "s/gpu3d_lane_st/lane_syn/;$2" $B/m.sv; echo '`undef ALTERA_RESERVED_QIS'; } > $B/$1.sv
  $V --binary --timing -j 4 -Wno-fatal -Wno-lint -Wno-style --top-module tb --Mdir $B/$1 $B/sim.sv $B/$1.sv sim/gpu3d/lane_st/tb.sv > $B/$1.log 2>&1 || { grep %Error $B/$1.log; exit 2; }
  r=$($B/$1/Vtb | grep '^lane_st'); echo "$1: $r"; if [ $1 = same ]; then [[ $r == *" 0 differ" ]] || f=1; else [[ $r != *" 0 differ" ]] || f=1; fi; }
t same ""; t const 's/load_const_value(12)/load_const_value(11)/'; t noround 's/loadconst(rnd)/loadconst(1'"'b0"')/'; t sign 's/signed_may("false")/signed_may("true")/'; t clock 's/ena({1.b0, en, ea})/ena({1'"'b0"', 1'"'b1"', ea})/'
[ $f = 0 ] && echo "lane_st: the same, four wrong settings caught" || echo "lane_st: FAIL"; exit $f
