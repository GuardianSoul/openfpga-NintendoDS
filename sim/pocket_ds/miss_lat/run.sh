#!/bin/bash
# sim/pocket_ds/miss_lat/run.sh TAG [+load=N ...] [-- +define+X]   (Verilator, nice 10; build in build/miss-lat/TAG)
set -euo pipefail
cd "$(dirname "$0")/../../.."
V=build/tools/oss-cad-suite/bin/verilator
tag=$1; shift; D=(); A=(); G=()
for x in "$@"; do case $x in +define+*) D+=("$x");; -G*) G+=("$x");; *) A+=("$x");; esac; done
O=build/miss-lat/$tag; mkdir -p "$O"
if [ ! -x "$O/Vtb_miss_lat" ]; then
nice -n 10 $V --binary --timing -j 4 -O2 -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-MULTIDRIVEN --top-module tb_miss_lat "${D[@]}" "${G[@]}" -Mdir "$O" \
  sim/phase1/sim_prims.sv sim/phase1/sdram_chip_model.sv rtl/pocket/nds_sdram_mc.sv rtl/pocket/nds_sdram_bus.sv rtl/pocket/nds_cdc.sv \
  rtl/pocket/nds_x2b.sv rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/ds/nds_ram.sv rtl/ds/nds_vram.sv sim/pocket_ds/miss_lat/tb.sv \
  > "$O/build.log" 2>&1 || { grep -m8 -i error "$O/build.log"; exit 2; }
fi
nice -n 10 "$O/Vtb_miss_lat" "${A[@]}" 2>&1 | grep -E "MISS_LAT|S_GBLK|w_valid|DATA|Fatal|ERROR|chip" | head -20
