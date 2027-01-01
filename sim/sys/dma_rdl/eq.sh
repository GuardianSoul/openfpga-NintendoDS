#!/bin/bash
# sim/sys/dma_rdl/eq.sh [OLD_REF]   sys_dma RDL (the count's decrement in logic) against the DSP block's version, register by register
# (yosys, unbounded: equiv_simple / equiv_induct), with the card's parameters and with 16-bit pairs on; RDL 0 against OLD_REF's file;
# then DMA_RDL_MUT, which must leave points unproven.
# Stale since 4a1835f02: OLD has no port hb_run, so every case stops with "Can't match gate port". sim/ds/addreg_eq.py dma dma-inv proves the present
# form of the count (one adder for the row's count, too) against the source before it.
set -u; cd "$(dirname "$0")/../../.."; O=build/dma_rdl; mkdir -p $O; old=${1:-7cd92426b}
Y=${YOSYS:-build/tools/oss-cad-suite/bin/yosys}; dep="rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv rtl/ds/nds_ram.sv rtl/sys/sys_ram.sv"
git show "$old:rtl/sys/sys_dma.sv" > $O/old.sv; cp rtl/sys/sys_dma.sv $O/new.sv; bad=0
eq() {  # TAG want(0: equal, 1: must differ) GOLD GOLDP GATE GATEP
  local pre='hierarchy -top sys_dma; proc; delete */t:$print */t:$check; flatten; opt -full; memory -nomap; memory_map; opt -full; async2sync; opt_clean -purge'
  local sl='read_slang -DSYNTHESIS --top sys_dma --allow-use-before-declare'
  printf '%s\n' "plugin -i slang" "$sl $4 $dep $3" "$pre" "rename sys_dma gold" "design -stash gold" "$sl $6 $dep $5" "$pre" "rename sys_dma gate" "design -stash gate" \
    "design -copy-from gold -as gold gold" "design -copy-from gate -as gate gate" "equiv_make gold gate eq" "hierarchy -top eq" "opt_clean" "equiv_struct" "equiv_simple -undef" \
    "equiv_induct -undef" "equiv_status" > $O/$1.ys
  timeout 900 nice -n 10 "$Y" -q -l $O/$1.log $O/$1.ys > $O/$1.out 2>&1; local rc=$? r u
  r=$(grep -hE "Of those cells|Found a total of" $O/$1.log | tail -1); u=$(sed -nE 's/.* ([0-9]+) (are )?unproven.*/\1/p' <<< "$r")
  if [ $rc != 0 ] || [ -z "$u" ]; then echo "$1: ERROR rc $rc $(grep -h ERROR $O/$1.log $O/$1.out | head -1)"; bad=1; return; fi
  if { [ "$2" = 0 ] && [ "$u" = 0 ]; } || { [ "$2" = 1 ] && [ "$u" != 0 ]; }; then echo "$1: ok   $r"; else echo "$1: FAIL $r"; bad=1; fi
}
C="-G FAST=1 -G FILL1=1 -G HBA=${HBA:-1}"; P="$C -G UALL=1 -G PAIR=1"
eq off-card  0 $O/old.sv "$C" $O/new.sv "$C -G RDL=0"
eq off-pair  0 $O/old.sv "$P" $O/new.sv "$P -G RDL=0"
eq rdl-card  0 $O/old.sv "$C" $O/new.sv "$C -G RDL=1"
eq rdl-hba0  0 $O/old.sv "-G FAST=1 -G FILL1=1 -G HBA=0" $O/new.sv "-G FAST=1 -G FILL1=1 -G HBA=0 -G RDL=1"
eq rdl-pair  0 $O/old.sv "$P" $O/new.sv "$P -G RDL=1"
eq mut-card  1 $O/old.sv "$C" $O/new.sv "$C -G RDL=1 -DDMA_RDL_MUT"
eq mut-pair  1 $O/old.sv "$P" $O/new.sv "$P -G RDL=1 -DDMA_RDL_MUT"
[ $bad = 0 ] && echo PASS || { echo FAIL; exit 1; }
