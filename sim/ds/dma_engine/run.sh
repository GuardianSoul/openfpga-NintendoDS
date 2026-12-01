#!/bin/bash
# sim/ds/dma_engine/run.sh TAG UALL RFIX [MUTANT_DEFINE]   (Verilator, nice 10, -j 4; build in build/dma-engine/TAG)
# env: PMM (nds_fabric DMA_PMM, default 0 = the card), FAB (the nds_fabric source, default rtl/ds/nds_fabric.sv)
set -euo pipefail
cd "$(dirname "$0")/../../.."
V=build/tools/oss-cad-suite/bin/verilator
tag=$1; ua=$2; rf=$3; mut=${4:-}
O=${OUT:-build/dma-engine}/$tag; pmm=${PMM:-0}; fab=${FAB:-rtl/ds/nds_fabric.sv}; rm -rf "$O"; mkdir -p "$O"
D=(); [ -n "$mut" ] && D=(+define+"$mut")
nice -n 10 $V --binary --timing -j 4 -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-MULTIDRIVEN --top-module tb_dma_engine \
  -GUALL=$ua -GRFIX=$rf -GPMM=$pmm "${D[@]}" -Mdir "$O" \
  rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/ds/nds_ram.sv rtl/sys/sys_ram.sv rtl/ds/nds_dsp_add.sv \
  rtl/sys/sys_dma.sv "$fab" rtl/ds/nds_vram.sv sim/ds/dma_engine/tb.sv > "$O/build.log" 2>&1 || { tail -30 "$O/build.log"; exit 2; }
nice -n 10 "$O/Vtb_dma_engine" > "$O/run.log" 2>&1 || true
grep -E "ROUTE|CHECK|DMA_ENGINE|MISMATCH|fatal|Error|ERROR" "$O/run.log" | head -60
rm -rf "$O"/*.cpp "$O"/*.o "$O"/*.a "$O"/*.h "$O"/*.d 2>/dev/null || true
