#!/bin/bash
# sim/pocket_ds/ring_wait/build.sh TAG [-GRA=1 -GHOTR=1 +define+X]: the bench in build/ring-wait/TAG
set -euo pipefail
cd "$(dirname "$0")/../../.."; t=$1; shift; O=build/ring-wait/$t; mkdir -p "$O"
nice -n 10 tools/verilator-locked --binary --timing -j 4 -O2 -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-MULTIDRIVEN --top-module tb_ring_wait "$@" -Mdir "$O" \
  sim/phase1/sim_prims.sv sim/phase1/sdram_chip_model.sv rtl/pocket/nds_{sdram_mc,sdram_bus,cdc}.sv rtl/gpu3d/gpu3d_ram.sv rtl/ds/nds_g3d_ring.sv \
  sim/pocket_ds/ring_wait/tb.sv > "$O/build.log" 2>&1 || { grep -m12 -iE "%error|error:" "$O/build.log"; exit 2; }
