#!/bin/bash
# sim/ds/fab_pwload/eq_pwl.sh [OLD_REF]   nds_fabric's PWL against OLD_REF's nds_fabric (yosys, by induction, unbounded), register by register and output by
# output, with the DMA set's parameters as elaborated. off: PWL 0, every register under its own name. on: PWL 1; pw_a, pw_g, pw_be and pw_own are compared where
# they are read (pwl_used: while a word is posted, pw_be and pw_own only for a single word). mut: a planted bug, FAB_PWA_MUT (one gathered halfword goes to the
# address on the bus), which must leave points unproven. on and mut hold rst low: in a reset clock in which a posted block's end is acknowledged pw_v stays up for
# one more clock (so before PWL, too) while pw_g falls, and the two versions show different byte enables in it; rst2: two clocks of reset clear pw_v in both.
set -u; cd "$(dirname "$0")/../../.."; O=build/fab_pwl; mkdir -p $O; old=${1:-5836ec8c0}
Y=${YOSYS:-build/tools/oss-cad-suite/bin/yosys}; bad=0
dep="rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/ds/nds_ram.sv rtl/sys/sys_ram.sv rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv"
git show "$old:rtl/ds/nds_fabric.sv" > $O/old.sv; cp rtl/ds/nds_fabric.sv $O/new.sv
U="(* keep *) wire [56:0] pwl_used = {57{pw_v}} \& {pw_g, pw_a, {36{!pw_g}} \& {pw_be, pw_own}};"
for v in old new; do sed -i 's/\$error(/$display(/; s/\$fatal(1, /$display(/' $O/$v.sv; sed -i "s/^endmodule/    $U\nendmodule/" $O/$v.sv; done
# (the four and the wires made of them get their own names for "on", so that they are not paired where nobody reads them)
sed -E 's/\bpw_(a|g|be|own|dm|bm)\b/pwn_\1/g; s/\bwg_q\b/wgn_q/g' $O/new.sv > $O/newn.sv
for v in old newn; do sed -E '0,/input +logic +rst,/s//input logic rst_in,/' $O/$v.sv | sed "s/^endmodule/    wire rst = 1'b0;\nendmodule/" > $O/${v}_r.sv; grep -q rst_in $O/${v}_r.sv || exit 1; done
grep -c "pwl_used" $O/old.sv $O/new.sv $O/newn.sv | tr '\n' ' '; echo
eq() {  # TAG want(0: equal, 1: must differ) PARAMETERS OLD_FILE NEW_FILE PWL [DEFINE]
  local pre='hierarchy -top nds_fabric; proc; delete */t:$print */t:$check; flatten; opt -full; memory -nomap; memory_map; opt -full; async2sync; opt_clean -purge; expose w:pwl_used'
  local sl='read_slang -DSYNTHESIS --top nds_fabric --allow-use-before-declare' p; p=$(for x in $3; do echo -n "-G $x "; done)
  printf '%s\n' "plugin -i slang" "$sl $p $dep $O/$4.sv" "$pre" "rename nds_fabric gold" "design -stash gold" "$sl $p -G PWL=$6 ${7:+-D$7} $dep $O/$5.sv" "$pre" "rename nds_fabric gate" "design -stash gate" \
    "design -copy-from gold -as gold gold" "design -copy-from gate -as gate gate" "equiv_make gold gate eq" "hierarchy -top eq" "opt_clean" "equiv_struct" "equiv_simple -undef" \
    "equiv_struct" "equiv_induct -undef" "equiv_status" > $O/$1.ys
  timeout 1500 nice -n 10 "$Y" -q -l $O/$1.log $O/$1.ys > $O/$1.out 2>&1; local rc=$? r u
  r=$(grep -hE "Of those cells|Found a total of" $O/$1.log | tail -1); u=$(sed -nE 's/.* ([0-9]+) (are )?unproven.*/\1/p' <<< "$r")
  if [ $rc != 0 ] || [ -z "$u" ]; then echo "$1: ERROR rc $rc $(grep -h ERROR $O/$1.log $O/$1.out | head -1)"; bad=1; return; fi
  if { [ "$2" = 0 ] && [ "$u" = 0 ]; } || { [ "$2" = 1 ] && [ "$u" != 0 ]; }; then echo "$1: ok   $r"; else echo "$1: FAIL $r"; bad=1; fi
}
C="OAM_SHARE=1 BOOT_SRAM=1 MR_BLOCK=1 A9_BW=0 A7_FIRST=0 A7_IO=1 DMA_FAST=1 DMA_RA=1 DMA_B8=1 DMA_B16=1 DMA_PACE=1 DMA_PCR=24 DMA_PACE_GX=34 DMA_GX=3 A9_CWF=1 DMA_PW=1 BLK_ST=3 DMA_WG=1 A9_WG=7 PO_WD=1 GSEL=1 UGO=1 IOHQ=1 FQ3=1 UGA=1 ACKQ=1 DMA_IOF=5 SS_Q=1 SQ_T=1 SS_FRO=1 RDZ=1 GX_REL=1 SN_FIRST=1 DMA_PMM=0 DMA_PMM16=0 DMA_RAW=1 DMA_VRP=5 DMA_UALL=1 CHEATS=1 GBA_SLOT=1 RA_ADD1=1 SQ_M10K=0 PWSD=1"
eq off 0 "$C" old new 0
eq on  0 "$C" old_r newn_r 1
eq mut 1 "$C" old_r newn_r 1 FAB_PWA_MUT
for x in old:0 new:1; do   # rst2: from any state
  printf '%s\n' "plugin -i slang" "read_slang -DSYNTHESIS --top nds_fabric --allow-use-before-declare $(for q in $C; do echo -n "-G $q "; done) $([ $x = new:1 ] && echo "-G PWL=1") $dep $O/${x%:*}.sv" \
    "hierarchy -top nds_fabric; proc; delete */t:\$print */t:\$check; flatten; opt -full; memory -nomap; memory_map; opt -full; async2sync; opt_clean" \
    "sat -seq 3 -prove-skip 2 -set rst 1 -prove pw_v 0 -verify" > $O/rst2.ys
  timeout 900 nice -n 10 "$Y" -q -l $O/rst2_${x%:*}.log $O/rst2.ys > $O/rst2.out 2>&1 && grep -q 'no model found: SUCCESS' $O/rst2_${x%:*}.log && echo "rst2 ${x%:*}: ok" || { echo "rst2 ${x%:*}: FAIL"; bad=1; }
done
[ $bad = 0 ] && echo PASS || { echo FAIL; exit 1; }
