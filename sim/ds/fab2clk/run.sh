#!/usr/bin/env bash
# The SDC gives the fabric's request (addr, wdata, be, we, cpu) two clocks to nds_ss and to nds_gpu3d's clear, fog and alpha registers and nds_l3d_xscroll's
# (scripts/build_ds.sh, "The fabric's request"). Proof: two copies, one with the request a whole clock late, hold the same in every register,
# given that the request was the same in the clock before io_go2 (nds_fabric checks that in every simulation: the mc_* $error).
# Planted: a request without io_go2, and a request that is not stable; both must be refuted. A few seconds.
cd "$(dirname "$0")/../../.."; D=sim/ds/fab2clk; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; rc=0
Y=${YOSYS:-build/tools/oss-cad-suite/bin/yosys}
python3 - "$T/g3.sv" <<'P'
import sys
g = open('rtl/ds/nds_gpu3d.sv').read(); i = g.index("            if (IO_CR && io_cr && io_we) case (io_addr[4:2])"); j = g.index("endcase", i) + 7
open(sys.argv[1], 'w').write(open('sim/ds/fab2clk/g3.sv.in').read().replace('@REGS@', g[i:j]))
P
one() { # name, must it hold (1/0), define, files
    n=$1; w=$2; d=$3; shift 3
    "$Y" -m slang -p "read_slang --top mc $d $*; hierarchy -top mc; proc; flatten; opt -full; async2sync; chformal -lower; sat -tempinduct -prove-asserts -set-assumes -set-init-zero -seq 1 -maxsteps 6 -verify" > "$T/$n.log" 2>&1
    if grep -q "Induction step proven: SUCCESS" "$T/$n.log"; then r=1; elif grep -q "model found for base case: FAIL" "$T/$n.log"; then r=0; else r=x; tail -5 "$T/$n.log"; fi
    [ "$r" = "$w" ] && echo "$n: $([ $r = 1 ] && echo proven || echo 'refuted (caught)')" || { echo "$n: WRONG ($r)"; rc=1; }
}
SS="rtl/pocket/nds_cdc.sv rtl/pocket/nds_ss.sv $D/ss.sv"
one nds_ss 1 "" $SS; one nds_ss-no-io_go2 0 "-D NOGO2" $SS; one nds_ss-not-stable 0 "-D NOSTABLE" $SS
one gpu3d-regs 1 "" "$T/g3.sv"; one gpu3d-regs-no-io_go2 0 "-D NOGO2" "$T/g3.sv"; one gpu3d-regs-not-stable 0 "-D NOSTABLE" "$T/g3.sv"
XS="rtl/ds/nds_l3d_xscroll.sv $D/xs.sv"
one xscroll 1 "" $XS; one xscroll-no-io_go2 0 "-D NOGO2" $XS; one xscroll-not-stable 0 "-D NOSTABLE" $XS
[ $rc = 0 ] && echo "FAB2CLK PASS" || echo "FAB2CLK FAIL"; exit $rc
