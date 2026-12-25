#!/bin/bash
# sim/pocket_ds/hot_card/build.sh TAG [-GHOT_CARD=0 ...] [+define+X]: the bench in build/hot-card/TAG
set -euo pipefail
cd "$(dirname "$0")/../../.."; t=$1; shift; O=build/hot-card/$t; mkdir -p "$O"
nice -n 10 tools/verilator-locked --binary --timing -j 4 -O2 -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-MULTIDRIVEN --top-module tb_hot_card "$@" -Mdir "$O" \
  sim/phase1/sim_prims.sv sim/phase1/sdram_chip_model.sv rtl/pocket/nds_{sdram_mc,sdram_bus,cdc,bport_share,save_read}.sv rtl/pocket/nds_sig.sv rtl/pocket/nds_bus_tests.sv \
  rtl/pocket/nds_apf_host.sv rtl/apf/core_bridge_cmd_lean.v rtl/apf/nds_dt_sdp.sv sim/pocket_ds/hot_card/tb.sv > "$O/build.log" 2>&1 || { grep -m8 -iE "%error|error:" "$O/build.log"; exit 2; }
rm -f "$O"/*.gch "$O"/*.o "$O"/*.a          # (about 220 MB a build)
