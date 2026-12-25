#!/bin/sh
# nds_vram (rtl/ds/nds_vram.sv, the card's parameters) against the DS's order of VRAM writes and VRAMCNT changes
# (sim/ds/tb_vram_order.sv): a write lands in the bank its own time's VRAMCNT maps, whatever VRAMCNT says when the
# core's write buffer lets it go (nds_io holds a VRAMCNT write while nds_vram's acked words wait); seeds 1-5.
# LOC=70: most requests stay in one 32-byte line (VR_RUP: -GRUP=1; mutants VRAM_RUPC_MUT, VRAM_RUPH_MUT, VRAM_RUPL_MUT; VR_CBLK: -GCBLK=1, VRAM_CBLKL_MUT, VRAM_CBLKF_MUT, VRAM_CBLKN_MUT)
#   vram_order.sh BUILD_DIR [EXTRA_VERILATOR_ARGS]     (e.g. +define+NDSIO_VCHOLD_MUT or +define+VRAM_BUSY_MUT: mutants, must FAIL)
set -e
B=$1; X=${2:-}
V=${VERILATOR:-$(dirname "$0")/../../tools/verilator-locked}
mkdir -p $B
$V --binary -j 8 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-MULTIDRIVEN $X \
   --top-module tb_vram_order -Mdir $B/obj rtl/gpu2d/gpu2d_pkg.sv rtl/ds/nds_ram.sv rtl/ds/nds_vram.sv rtl/ds/nds_io.sv sim/ds/tb_vram_order.sv \
   > $B/verilator.log 2>&1 || { grep -E "%Error" $B/verilator.log | head -20; exit 1; }
fail=0
for s in 1 2 3 4 5; do
  out=$($B/obj/Vtb_vram_order +seed=$s +cycles=${EQ_CYCLES:-400000} +loc=${LOC:-0} 2>&1 | grep -E "^VRAMORDER|^LINE|^NOT EX|^VRAMCNT write held|^PASS|^FAIL|^READ|^WORD|%Error|not drained" | head -7 | tr '\n' ' ')
  echo "$out"
  case "$out" in *PASS*) ;; *) fail=1 ;; esac
done
exit $fail
