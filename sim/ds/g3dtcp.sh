#!/bin/bash
# sim/ds/g3dtcp.sh BUILD [mut]: nds_g3d_tcp (rtl/ds/nds_gpu3d.sv) on random requests, flushes, restarts and block latencies
# (tb_g3dtcp.sv) at 16, 32 and 512 sets and queues of 16, 32 and 64. mut: its planted bugs instead, each to be caught.
# CYC: clocks a run. PF=1: the palette's blocks first; P2=1: its cache in 2 ways; HX=1: the texture sets mixed with the tag
cd "$(dirname "$0")/../.."; N=$PWD; B=$1; mkdir -p "$B"; B=$(cd "$B" && pwd); fail=0
sed -n '/^module nds_g3d_tcp/,/^endmodule/p; /^module nds_g3d_tcq/,/^endmodule/p; /^module nds_g3d_tcd/,/^endmodule/p; /^module nds_g3d_tcr/,/^endmodule/p; /^module nds_g3d_tch/,/^endmodule/p' rtl/ds/nds_gpu3d.sv > "$B/tcp.sv"
run() { # NAME SB TQL PQL [DEFINE]: every seed; 0 if all pass
    local d="$B/$1-$2-$3-$4" r=0 o; mkdir -p "$d"
    [ -n "$NOBUILD" ] || ${VERILATOR:-tools/verilator-locked} --binary --timing --assert -j 4 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL $5 --top-module tb_g3dtcp \
        -GSB=$2 -GTQL=$3 -GPQL=$4 -GPF=${PF:-0} -GP2=${P2:-0} -GHX=${HX:-0} -Mdir "$d" rtl/gpu3d/gpu3d_ram.sv "$B/tcp.sv" sim/ds/tb_g3dtcp.sv > "$d/v.log" 2>&1 || { grep -E "%Error|error:" "$d/v.log" | head; exit 2; }
    while read -r a; do
        o=$(nice -n 10 "$d/Vtb_g3dtcp" +cycles=${CYC:-400000} $a 2>&1 | grep -vE "^- |^$")
        if echo "$o" | grep -q "^PASS" && ! echo "$o" | grep -q "Error"; then [ -n "$5" ] || echo "$o" | grep "^g3dtcp"; else r=1; [ -n "$5" ] && { echo "$o" | head -1; return 1; }; echo "FAIL $a"; echo "$o" | head -4; fi
    done <<< "+seed=1
+seed=2 +flush=60 +gap=2
+seed=3 +flush=0 +pool=6
+seed=4 +flush=700 +sets=2 +gap=1
+seed=5 +flush=20000 +pool=3 +sets=12 +lat=80 +gap=1
+seed=6 +flush=1500 +gap=8 +lat=6
+seed=7 +stop=2000
+seed=8 +stop=700 +flush=300 +gap=1 +restart=1500"
    return $r
}
if [ "$2" = mut ]; then
    for m in SWEEP X1 SAME STALE FULL OWN HOLD LIM STOP $([ "${PF:-0}" = 1 ] && echo PF) $([ "${P2:-0}" = 1 ] && echo P2) $([ "${HX:-0}" = 1 ] && echo HX); do
        if o=$(run mut$m 4 5 5 +define+G3D_TCP_${m}_MUT) && o="$o$(run mut$m 9 5 5 +define+G3D_TCP_${m}_MUT)"; then echo "$m: NOT CAUGHT"; fail=1; else echo "$m: caught ($o)"; fi
    done
else
    for c in "4 5 5" "4 4 4" "5 5 6" "9 5 5" "9 6 5"; do run t $c || fail=1; done
fi
[ $fail = 0 ] && echo "g3dtcp PASS" || { echo "g3dtcp FAIL"; exit 1; }
