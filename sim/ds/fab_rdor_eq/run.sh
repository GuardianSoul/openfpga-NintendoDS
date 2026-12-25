#!/bin/sh
# nds_fabric with its read data register as an AND-OR of the sources (rd_ld / rd_n) against nds_fabric at REF (default
# c52b731b9, the state machine's loads), every output every cycle (a7_rdata is the register itself), random inputs
# with the masters' addresses in every region; rdata's loads are counted by source. Configurations: the card's, the
# card's with the boot ROM on chip (the S_RAM boot load), DMA_UALL, and fab_dsrc_eq's two
#   sim/ds/fab_rdor_eq/run.sh VERILATOR BUILD_DIR [REF] [EXTRA_DEFINES]      (mutant: -DFAB_RDOR_MUT)
set -e
V=$1; B=$2; REF=${3:-233b62334}; X=$4
mkdir -p $B
git show $REF:rtl/ds/nds_fabric.sv | sed 's/^module nds_fabric /module nds_fabric_ref /' > $B/nds_fabric_ref.sv
grep -q "module nds_fabric_ref" $B/nds_fabric_ref.sv
python3 sim/ds/fab_rdor_eq/mktb.py sim/ds/fab_dsrc_eq/tb.sv > $B/tb.sv
fail=0
#            name  RA B8 BW BS CWF POWD PACE PMM A7F UALL GBA
for cfg in "card   1  1  0  1  1   1    0    0   0   0    1" \
           "nogba  1  1  0  1  1   1    0    0   0   0    0" \
           "boot   1  1  0  0  1   1    0    0   0   0    1" \
           "uall   1  1  0  1  1   1    0    0   0   1    1" \
           "ra1    1  1  1  0  0   0    52   36  1   0    0" \
           "ra2    2  0  1  0  0   0    52   36  1   0    0"; do set -- $cfg
  d=$B/$1; mkdir -p $d
  $V --binary -j 4 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-MULTIDRIVEN $X --top-module tb_fab_rdor_eq \
     -GRA=$2 -GB8=$3 -GBW=$4 -GBS=$5 -GCWF=$6 -GPOWD=$7 -GPACE=$8 -GPMM=$9 -GA7F=${10} -GUALL=${11} -GGBA=${12} \
     -Mdir $d rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/ds/nds_ram.sv rtl/ds/nds_fabric.sv $B/nds_fabric_ref.sv $B/tb.sv > $d/verilator.log 2>&1 || { grep -E "%Error" $d/verilator.log | head -20; exit 1; }
  for s in 1 2 3; do
    out=$($d/Vtb_fab_rdor_eq +cycles=${EQ_CYCLES:-2000000} +seed=$s 2>&1 | grep -E "^fab_rdor_eq|^PASS|^FAIL|ERROR" | head -5 | tr '\n' ' ')
    echo "$1 seed $s: $out"
    case "$out" in *PASS*) ;; *) fail=1 ;; esac
  done
done
exit $fail
