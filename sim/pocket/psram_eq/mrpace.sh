#!/usr/bin/env bash
# Main RAM block reads one after the other, 32 and 64 bytes a request, in clk_sys (tb_mrpace.sv).
# env SBW_LC: the PSRAM latency code (6: 0.6.0; 4); FG: nds_mr_arb FG
set -euo pipefail
cd "$(dirname "$0")/../../.."
PATH=${TOOLS:-build/tools/oss-cad-suite/bin}:$PATH
out=build/mrpace${SBW_LC:-}${FG:+f$FG}${STREAM:+s$STREAM}${MUT:-}; rm -rf "$out"; mkdir -p "$out"
nice -n 10 tools/verilator-locked --binary --timing -O2 -j 3 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-MULTIDRIVEN \
    --top-module tb_mrpace -GSBW_LC=${SBW_LC:-6} -GFG=${FG:-0} -GSTREAM=${STREAM:-1} ${MUT:++define+$MUT} --Mdir "$out/obj" rtl/mem/psx_pq_psram.sv rtl/pocket/nds_psram.sv rtl/ds/nds_mr_arb.sv sim/phase1/cram_model.sv \
    sim/phase1/sim_prims.sv sim/pocket/psram_eq/tb_h1_eq.sv sim/pocket/psram_eq/tb_mrpace.sv > "$out/build.log" 2>&1 || { grep -E "%Error" "$out/build.log" | head >&2; exit 2; }
nice -n 10 "$out/obj/Vtb_mrpace" "$@"
