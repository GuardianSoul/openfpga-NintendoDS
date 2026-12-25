#!/bin/bash
# sim/ds/fab_pwload/eq.sh [OLD_REF]   nds_fabric whose pw_w4, pw_hf, pw_n and pw_hl load while nothing is posted against OLD_REF's nds_fabric (yosys, by
# induction, unbounded), register by register and output by output, with NDSPlay082's parameters as elaborated and with the gathering off (NDSPlay080's).
# The four are compared where they are read (pw_used: while a gathered line waits or goes out). Then a planted bug, FAB_PWL_MUT (they go on loading
# while the line goes out), which must leave points unproven.
set -u; cd "$(dirname "$0")/../../.."; O=build/fab_pwload; mkdir -p $O; old=${1:-e7c82026e}
Y=${YOSYS:-build/tools/oss-cad-suite/bin/yosys}; bad=0
dep="rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/ds/nds_ram.sv rtl/sys/sys_ram.sv rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv"
git show "$old:rtl/ds/nds_fabric.sv" > $O/old.sv; cp rtl/ds/nds_fabric.sv $O/new.sv
U="(* keep *) wire [5:0] pw_used = {6{pw_v \&\& (pw_g || pw_b8)}} \& {pw_hf, pw_w4, pw_hl, pw_n};"
for v in old new; do sed -i 's/\$error(/$display(/; s/\$fatal(1, /$display(/' $O/$v.sv; sed -i "s/^endmodule/    $U\nendmodule/" $O/$v.sv; done
# (the four and the two wires made of them get their own names in the new version, so that they are not paired where nobody reads them)
sed -i -E 's/\bpw_(w4|hf|n|hl|hb|bm)\b/pwn_\1/g' $O/new.sv
grep -c "pw_used" $O/old.sv $O/new.sv | tr '\n' ' '; echo
eq() {  # TAG want(0: equal, 1: must differ) PARAMETERS [DEFINE]
  local pre='hierarchy -top nds_fabric; proc; delete */t:$print */t:$check; flatten; opt -full; memory -nomap; memory_map; opt -full; async2sync; opt_clean -purge; expose w:pw_used'
  local sl='read_slang -DSYNTHESIS --top nds_fabric --allow-use-before-declare' p; p=$(for x in $3; do echo -n "-G $x "; done)
  printf '%s\n' "plugin -i slang" "$sl $p $dep $O/old.sv" "$pre" "rename nds_fabric gold" "design -stash gold" "$sl $p ${4:+-D$4} $dep $O/new.sv" "$pre" "rename nds_fabric gate" "design -stash gate" \
    "design -copy-from gold -as gold gold" "design -copy-from gate -as gate gate" "equiv_make gold gate eq" "hierarchy -top eq" "opt_clean" "equiv_struct" "equiv_simple -undef" \
    "equiv_struct" "equiv_induct -undef" "equiv_status" > $O/$1.ys
  timeout 1500 nice -n 10 "$Y" -q -l $O/$1.log $O/$1.ys > $O/$1.out 2>&1; local rc=$? r u
  r=$(grep -hE "Of those cells|Found a total of" $O/$1.log | tail -1); u=$(sed -nE 's/.* ([0-9]+) (are )?unproven.*/\1/p' <<< "$r")
  if [ $rc != 0 ] || [ -z "$u" ]; then echo "$1: ERROR rc $rc $(grep -h ERROR $O/$1.log $O/$1.out | head -1)"; bad=1; return; fi
  if { [ "$2" = 0 ] && [ "$u" = 0 ]; } || { [ "$2" = 1 ] && [ "$u" != 0 ]; }; then echo "$1: ok   $r"; else echo "$1: FAIL $r"; bad=1; fi
}
C="OAM_SHARE=1 BOOT_SRAM=1 MR_BLOCK=1 A9_BW=0 A7_FIRST=0 A7_IO=1 DMA_FAST=1 DMA_RA=1 DMA_B8=1 DMA_B16=1 DMA_PACE=1 DMA_PCR=24 DMA_PACE_GX=34 DMA_GX=3 A9_CWF=1 DMA_PW=1 BLK_ST=3 DMA_WG=1 A9_WG=7 PO_WD=1 GSEL=1 UGO=1 IOHQ=1 FQ3=1 UGA=1 ACKQ=1 DMA_IOF=5 SS_Q=1 SQ_T=1 SS_FRO=1 RDZ=1 GX_REL=1 SN_FIRST=1 DMA_PMM=0 DMA_PMM16=0 DMA_RAW=1 DMA_VRP=5 DMA_UALL=1 CHEATS=1 GBA_SLOT=1 RA_ADD1=1 SQ_M10K=0 PWSD=1"
eq card 0 "$C"
eq off  0 "$(sed -E 's/\b(BLK_ST|DMA_WG|A9_WG|DMA_PCR|DMA_PACE|DMA_UALL|DMA_VRP)=[0-9]+/\1=0/g; s/DMA_IOF=5/DMA_IOF=1/' <<< "$C")"
eq mut  1 "$C" FAB_PWL_MUT
[ $bad = 0 ] && echo PASS || { echo FAIL; exit 1; }
