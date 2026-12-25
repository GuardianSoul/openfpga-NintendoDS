#!/bin/bash
# sim/sys/dma_step/eq.sh [OLD_REF]   sys_dma with the addresses' steps taken at the registers' enables against OLD_REF's sys_dma, register by
# register and output by output (yosys, unbounded: equiv_simple / equiv_induct), for the card's parameters, NDSPlay080's, 0.6.0's defaults and
# both HBlank rules; then two planted bugs, which must leave points unproven: DMA_STEP_MUT (a halfword's step down borrows at the wrong
# value of bit 1) and DMA_SD_MUT (the carry into the high bits lost).
set -u; cd "$(dirname "$0")/../../.."; O=build/dma_step; mkdir -p $O; old=${1:-e7c82026e}
Y=${YOSYS:-build/tools/oss-cad-suite/bin/yosys}; dep="rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv rtl/ds/nds_ram.sv rtl/sys/sys_ram.sv"
[ -f $O/old.sv ] && [ -n "${KEEP_OLD:-}" ] || git show "$old:rtl/sys/sys_dma.sv" > $O/old.sv
# (two wires that were second names of the controls' registers go, so that the registers have the same names on both sides)
sed -i -E '/^ *wire \[1:0\] +(sctl_e|actl) +=/d; s/\bsctl_e\b/e_sctl/g; s/\bactl\b/e_dctl/g' $O/old.sv; cp rtl/sys/sys_dma.sv $O/new.sv; bad=0
eq() {  # TAG want(0: equal, 1: must differ) PARAMETERS [DEFINE]
  local pre='hierarchy -top sys_dma; proc; delete */t:$print */t:$check; flatten; opt -full; memory -nomap; memory_map; opt -full; async2sync; opt_clean -purge'
  local sl='read_slang -DSYNTHESIS --top sys_dma --allow-use-before-declare' p; p=$(for x in $3; do echo -n "-G $x "; done)
  printf '%s\n' "plugin -i slang" "$sl $p $dep $O/old.sv" "$pre" "rename sys_dma gold" "design -stash gold" "$sl $p ${4:+-D$4} $dep $O/new.sv" "$pre" "rename sys_dma gate" "design -stash gate" \
    "design -copy-from gold -as gold gold" "design -copy-from gate -as gate gate" "equiv_make gold gate eq" "hierarchy -top eq" "opt_clean" "equiv_struct" "equiv_simple -undef" \
    "equiv_induct -undef" "equiv_status" > $O/$1.ys
  timeout 900 nice -n 10 "$Y" -q -l $O/$1.log $O/$1.ys > $O/$1.out 2>&1; local rc=$? r u
  r=$(grep -hE "Of those cells|Found a total of" $O/$1.log | tail -1); u=$(sed -nE 's/.* ([0-9]+) (are )?unproven.*/\1/p' <<< "$r")
  if [ $rc != 0 ] || [ -z "$u" ]; then echo "$1: ERROR rc $rc $(grep -h ERROR $O/$1.log $O/$1.out | head -1)"; bad=1; return; fi
  if { [ "$2" = 0 ] && [ "$u" = 0 ]; } || { [ "$2" = 1 ] && [ "$u" != 0 ]; }; then echo "$1: ok   $r"; else echo "$1: FAIL $r"; bad=1; fi
}
C="FAST=1 FILL1=1 UALL=1 PAIR=1 RDL=1"
eq card  0 "$C"
eq hba   0 "$C HBA=1"
eq hbm   0 "$C HBM=1"
eq p080  0 "FAST=1 FILL1=1 RDL=1"
eq off   0 ""
eq mut-borrow 1 "$C" DMA_STEP_MUT
eq mut-carry  1 "$C" DMA_SD_MUT
[ $bad = 0 ] && echo PASS || { echo FAIL; exit 1; }
