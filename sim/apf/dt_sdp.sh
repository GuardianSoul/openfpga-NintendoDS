#!/usr/bin/env bash
# nds_dt_sdp against mf_datatable on core_top_ds's traffic (tb_dt_sdp.sv). dt_sdp.sh [seeds=4] [MUTANT_DEFINE]
set -euo pipefail
cd "$(dirname "$0")/../.."
PATH=${TOOLS:-build/tools/oss-cad-suite/bin}:$PATH
seeds=${1:-4}; mut=${2:-}; out=build/dt_sdp${mut:+_$mut}; rm -rf "$out"; mkdir -p "$out"
verilator --binary --timing -j 4 -Wno-fatal -Wno-WIDTH -Wno-UNUSEDSIGNAL ${mut:++define+$mut} --top-module tb_dt_sdp --Mdir "$out/obj" \
    rtl/apf/nds_dt_sdp.sv sim/probe/mf_datatable_model.sv sim/apf/tb_dt_sdp.sv > "$out/build.log" 2>&1 || { grep -E "%Error" "$out/build.log" | head; exit 1; }
rc=0
for s in $(seq 1 "$seeds"); do "$out/obj/Vtb_dt_sdp" +seed=$s > "$out/run$s.log" 2>&1 || true; grep -E "^(PASS|FAIL)" "$out/run$s.log" | tail -1; grep -q '^PASS' "$out/run$s.log" || rc=1; done
exit $rc
