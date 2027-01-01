#!/bin/bash
# nds_fabric RDC: the read word's three groups and the posted word, chosen by a number of two bits, are the words a select each gives, in every clock that loads them. For all values
# of the registers and the inputs (Yosys, no induction needed), given what RDZ asks for: of VRAM's word or a WiFi half, the GBA slot's and the 3D engine's only one is there.
# The four planted bugs must be refuted.   sim/ds/dma_engine/rdc.sh   (KEEP=DIR keeps the logs)
set -uo pipefail; cd "$(dirname "$0")/../../.."
Y=${YOSYS:-build/tools/oss-cad-suite/bin/yosys}; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; rc=0
# NDSPlay111's settings, from its synthesis report
P="OAM_SHARE=1 BOOT_SRAM=1 MR_BLOCK=1 A9_BW=0 A7_FIRST=0 A7_BH=1 A7_CL=1 A7_IO=1 DMA_FAST=1 DMA_RA=1 DMA_B8=1 DMA_B16=1 DMA_PACE=95 DMA_PCR=24 DMA_PACE_GX=33 DMA_GX=3 A9_CWF=1 DMA_PW=1
 BLK_ST=63 DMA_WG=1 A9_WG=15 PO_WD=1 GSEL=1 UGO=1 IOHQ=1 FQ3=1 UGA=1 ACKQ=1 DMA_IOF=5 SS_Q=1 SQ_T=1 SS_FRO=1 SWPL=1 RDZ=1 GX_REL=1 SN_FIRST=3 DMA_PMM=36 DMA_PMM16=32 DMA_A7=1 DMA_RAW=1
 DMA_VRP=7 DMA_UALL=1 CHEATS=1 NM=3 GBA_SLOT=1 RA_ADD1=1 SQ_M10K=0 PWSD=1 PWL=1 RDC=1"
sed 's/\$error(/$display(/' rtl/ds/nds_fabric.sv > "$T/f.sv"
one() { # name, 1: must hold, 0: must be refuted, define
    "$Y" -m slang -p "read_slang -DFAB_RDC_PROOF $3 --top nds_fabric $(printf -- '-G %s ' $P) --allow-use-before-declare rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/ds/nds_ram.sv $T/f.sv
hierarchy -top nds_fabric; proc; delete */t:\$print; flatten; opt -full; async2sync; chformal -lower; delete t:\$print t:\$check; memory -nomap; select -module nds_fabric; expose -evert t:\$mem_v2; select -clear; opt -full; dffunmap; delete t:\$dff
stat; sat -prove-asserts -verify" > "$T/$1.log" 2>&1
    n=$(grep -oE '\$assert +[0-9]+|[0-9]+ +\$assert' "$T/$1.log" | grep -oE '[0-9]+' | tail -n 1)
    if grep -q "SAT proof finished - no model found: SUCCESS" "$T/$1.log"; then r=1; elif grep -q "SAT proof finished - model found: FAIL" "$T/$1.log"; then r=0; else r=x; tail -15 "$T/$1.log"; fi
    [ "$r" = "$2" ] && echo "$1: $([ $r = 1 ] && echo "proven ($n assertions)" || echo 'refuted (caught)')" || { echo "$1: WRONG ($r)"; rc=1; }
    [ -n "${KEEP:-}" ] && cp "$T/$1.log" "$KEEP/"
}
one rdc 1 ""; for m in MEM OAM VR W; do one "rdc-$m" 0 "-DFAB_RDC_${m}_MUT"; done
[ $rc = 0 ] && echo "RDC PASS" || echo "RDC FAIL"; exit $rc
