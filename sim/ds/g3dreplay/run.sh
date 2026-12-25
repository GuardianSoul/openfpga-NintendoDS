#!/bin/sh
# g3dreplay/run.sh BUILD_DIR "VERILATOR -G/+define OPTIONS" SVC LAT N M TRACE...   (VERILATOR: the binary, default tools/verilator-locked)
# TCP=1: nds_g3d_tcp (options TQL, PQL) instead of two nds_g3d_cache2
set -e
cd "$(dirname "$0")/../../.."; B=$1; O=$2; A="$3 $4 $5 $6"; shift 6; mkdir -p $B
sed -n '/^module nds_g3d_cache2/,/^endmodule/p; /^module nds_g3d_tc[pqdrh]\b/,/^endmodule/p' rtl/ds/nds_gpu3d.sv > $B/c2.sv
[ -n "$NOBUILD" ] || ${VERILATOR:-tools/verilator-locked} --cc --exe --build --no-timing -j 4 -O3 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-MULTIDRIVEN $O --top-module g3dreplay_top -Mdir $B/obj \
  rtl/gpu3d/gpu3d_ram.sv rtl/ds/nds_lcache.sv $PWD/$B/c2.sv sim/ds/g3dreplay/top${TCP:+_tcp}.sv $PWD/sim/ds/g3dreplay/tb.cpp > $B/verilator.log 2>&1 || { grep -E "%Error|error:" $B/verilator.log | head; exit 1; }
for t in "$@"; do echo "$(basename $t): $(nice -n 10 $B/obj/Vg3dreplay_top $t $A | tail -1)"; done
