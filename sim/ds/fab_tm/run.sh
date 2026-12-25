#!/bin/bash
# nds_fabric SQ_T 1 against nds_fabric at REF (default b2b24f1b5), every output and the copy queue every cycle, random inputs.
#   sim/ds/fab_tm/run.sh BUILD_DIR [REF] [EXTRA_DEFINES]      (mutant: -DFAB_SQT_MUT)      ONLY=card: one configuration      ACKQ=1: nds_fabric ACKQ too (mutant: -DFAB_ACKQ_MUT)      TM=60: FAB_TM bits 4, 8, 16, 32 (128: UGA, mutant FAB_UGA_MUT; FAB_FQ3_MUT, FAB_FQCR_MUT, mutants FAB_GSEL_MUT, FAB_UGO_MUT, FAB_IOHQ_MUT)
#   FRO=1: nds_fabric SS_FRO, equal with SSM=1 (no request) and SSM=2 (requests only while the fabric is idle); SSM=0 must differ
set -euo pipefail
cd "$(dirname "$0")/../../.."
V=/home/user/Git/NDS_Pocket/tools/verilator-locked; [ -x $V ] || V=tools/verilator-locked; B=$1; REF=${2:-b2b24f1b5}; X=${3:-}
mkdir -p "$B"
git show "$REF:rtl/ds/nds_fabric.sv" | sed 's/^module nds_fabric /module nds_fabric_ref /' > "$B/nds_fabric_ref.sv"; grep -q "module nds_fabric_ref" "$B/nds_fabric_ref.sv"
python3 sim/ds/fab_rdor_eq/mktb.py sim/ds/fab_dsrc_eq/tb.sv > "$B/tb0.sv"; python3 sim/ds/fab_tm/mktb.py "$B/tb0.sv" > "$B/tb.sv"
fail=0
#            name  IOF RAW UALL SQT
for cfg in "card  1 1 0 1" "off   1 1 0 0" "iof5  5 1 1 1"; do set -- $cfg
  [ -z "${ONLY:-}" ] || [ "$ONLY" = "$1" ] || continue
  d=$B/$1; mkdir -p "$d"
  nice -n 10 $V --binary -j 4 -O2 -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-MULTIDRIVEN -Wno-PINMISSING $X --top-module tb_fab_tm \
     -GIOF=$2 -GRAW=$3 -GUALL=$4 -GSQT=$5 -GACKQ=${ACKQ:-0} -GTM=${TM:-0} -GFRO=${FRO:-0} -GSSM=${SSM:-0} -GRA=1 -GB8=1 -GBW=0 -GBS=1 -GCWF=1 -GPOWD=1 -GPACE=0 -GPMM=0 -GA7F=0 -GGBA=1 \
     -Mdir "$d" rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/ds/nds_ram.sv rtl/ds/nds_io.sv rtl/ds/nds_fabric.sv "$B/nds_fabric_ref.sv" "$B/tb.sv" > "$d/verilator.log" 2>&1 || { grep -E "%Error" "$d/verilator.log" | head -20; exit 1; }
  for s in 1 2 3; do
    out=$(nice -n 10 "$d/Vtb_fab_tm" +cycles=${EQ_CYCLES:-2000000} +seed=$s 2>&1 | grep -E "^fab_tm|rror:|^PASS|^FAIL|ERROR|^DIFF" | head -6 || true)
    echo "$1 seed $s: $out"; case "$out" in *ERROR*|*rror:*) fail=1 ;; *PASS*) ;; *) fail=1 ;; esac
  done
done
exit $fail
