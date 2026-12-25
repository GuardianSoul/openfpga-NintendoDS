#!/bin/bash
# nds_fabric SS_FRO: a save state's request at every clock of an SRAM access while register copies wait. sim/ds/ss_frown/run.sh BUILD_DIR
# SS_FRO 1 must pass, 0 (as before) must fail; at FAB_TM 0 and at the card's 511
set -euo pipefail
cd "$(dirname "$0")/../../.."
V=/home/user/Git/NDS_Pocket/tools/verilator-locked; [ -x $V ] || V=tools/verilator-locked; B=$1; rc=0
for c in "1 511 PASS" "1 0 PASS" "0 511 FAIL" "0 0 FAIL"; do set -- $c; d=$B/f$1_$2; mkdir -p "$d"
  nice -n 10 $V --binary -j 4 -O2 --timing -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-MULTIDRIVEN -Wno-PINMISSING --top-module tb_ss_frown -GFRO=$1 -GTM=$2 -Mdir "$d" \
     rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/ds/nds_ram.sv rtl/ds/nds_fabric.sv rtl/ds/nds_fr_arb.sv rtl/pocket/nds_sram.sv sim/ds/ss_frown/tb.sv > "$d/v.log" 2>&1 || { grep -E "%Error" "$d/v.log" | head; exit 1; }
  o=$(nice -n 10 "$d/Vtb_ss_frown" +verilator+error+limit+1000000000 2>&1 || true); echo "$o" | grep -v "HNQ:\|\$finish\|^- " | head -12; n=$(echo "$o" | grep -c "HNQ:" || true); [ "$n" = 0 ] || echo "  (nds_sram HNQ's own check: $n times)"
  echo "$o" | grep -q "SS_FROWN $3\$" || { echo "UNEXPECTED: wanted $3"; rc=1; }
done
[ $rc = 0 ] && echo "ss_frown: as expected"; exit $rc
