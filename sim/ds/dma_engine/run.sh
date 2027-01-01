#!/bin/bash
# sim/ds/dma_engine/run.sh TAG UALL RFIX [MUTANT_DEFINE]   (Verilator, nice 10, -j 4; build in build/dma-engine/TAG)
# env: IOF (DMA_IOF, default 1 = the card), PMM (nds_fabric DMA_PMM, default 0 = the card), PACE (DMA_PACE), RAW (DMA_RAW), FAB (the nds_fabric source, default rtl/ds/nds_fabric.sv)
set -euo pipefail
cd "$(dirname "$0")/../../.."
V=$PWD/tools/verilator-locked      # (one Verilator build on a machine at a time: the build only; the tree's own copy, as main's is not on the Laptop)
tag=$1; ua=$2; rf=$3; mut=${4:-}
O=${OUT:-build/dma-engine}/$tag; pmm=${PMM:-0}; fab=${FAB:-rtl/ds/nds_fabric.sv}; rm -rf "$O"; mkdir -p "$O"
D=(); [ -n "$mut" ] && D=(+define+"$mut")
nice -n 10 $V --binary --timing -j 4 -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-MULTIDRIVEN --top-module tb_dma_engine \
  -GUALL=$ua -GRFIX=$rf -GPMM=$pmm -GPACE=${PACE:-0} -GRAW=${RAW:-0} -GVRP=${VRP:-0} -GPAIR=${PAIR:-0} -GIOF=${IOF:-1} -GLOAD=${LOAD:-0} -GSN=${SN:-0} -GPDR=${PDR:-0} -GSSQ=${SSQ:-0} -GWG=${WG:-0} -GA9WG=${A9WG:-0} -GGLC=${GLC:-0} -GWGTEST=${WGTEST:-0} -GBLK=${BLK:-0} -GBLKTEST=${BLKTEST:-0} -GVSTEST=${VSTEST:-0} -GSQT=${SQT:-0} -GTMQ=${TMQ:-0} -GPCR=${PCR:-0} -GPFR=${PFR:-0} -GEP=${EP:-0} -GB16=${B16:-0} -GG16=${G16:-8} -GMRD=${MRD:-12} -GMRS=${MRS:-0} -GGXP=${GXP:-0} -GPGX=${PGX:-34} -GGXONLY=${GXONLY:-0} -GSSTEST=${SSTEST:-0} -GRUP=${RUP:-0} -GA7CL=${A7CL:-0} -GDA7=${DA7:-0} -GRUN=${RUN:-0} -GOPN=${OPN:-0} -GSC=${SC:-0} -GA7TEST=${A7TEST:-0} "${D[@]}" -Mdir "$O" \
  rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/ds/nds_ram.sv rtl/sys/sys_ram.sv rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv \
  rtl/sys/sys_dma.sv "$fab" rtl/ds/nds_vram.sv rtl/ds/nds_vslot.sv sim/ds/dma_engine/tb.sv > "$O/build.log" 2>&1 || { tail -30 "$O/build.log"; exit 2; }
nice -n 10 "$O/Vtb_dma_engine" ${ARGS:-} > "$O/run.log" 2>&1 || true
grep -E "ROUTE|CHECK|LOAD|GXFIFO|SSTEST|GX_PORT|DMA_ENGINE|MISMATCH|fatal|Error|ERROR" "$O/run.log" | grep -v "CHECK .* errors 0 " | head -80; grep -E "errors [1-9]|DMA_ENGINE" "$O/run.log" | tail -2
rm -rf "$O"/*.cpp "$O"/*.o "$O"/*.a "$O"/*.h "$O"/*.d "$O"/*.gch 2>/dev/null || true
