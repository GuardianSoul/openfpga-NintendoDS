#!/bin/bash
# Every unit with LQ off is OLD_ROOT's (its rtl/ from git archive), register by register, for all inputs (Yosys): off.sh OLD_ROOT [disp|dma|vid|xs [on]]
# "on": the control, the new side with LQ 1 (disp: with a planted change), which must not be proven
set -uo pipefail; cd "$(dirname "$0")/../../.."; old=$1; O=build/lq-off; mkdir -p "$O"; bad=0
Y=${YOSYS:-build/tools/oss-cad-suite/bin/yosys}
one() { # MODULE FILE "PARAMETERS" "new outputs" "new inputs" LQ
  local m=$1 f=$2 p=$3 no=$4 ni=$5 lq=$6 t=$O/$1.$6 s mm="memory_map;"; [ $m = nds_video ] && mm="memory_map -rom-only;"      # (its three memories stay whole: one name, one shape; their inputs are compared)
  # (the sums in DSP blocks as their simulation models: without ALTERA_RESERVED_QIS; the simulation checks' $error, which the front end refuses, as $display)
  s="read_slang -DSYNTHESIS --top $m --allow-use-before-declare"
  for x in gold:$old/$f gate:$f; do sed 's/\$error(/$display(/; s/\$fatal(1, /$display(/; s/\$fatal;/$display("");/' "${x#*:}" > "$t.${x%%:*}.sv"; done
  { echo "plugin -i slang"
    echo "$s $p $t.gold.sv $old/rtl/sys/sys_ram.sv $old/rtl/ds/nds_ram.sv $old/rtl/ds/nds_dsp_add.sv $old/rtl/ds/nds_dsp_add2.sv"; echo "hierarchy -top $m; proc; delete */t:\$print */t:\$check; flatten; opt -full; memory -nomap; $mm opt -full; async2sync; opt_clean -purge; rename $m gold; design -stash gold"
    echo "$s $p -G LQ=$lq $t.gate.sv rtl/sys/sys_ram.sv rtl/ds/nds_ram.sv rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv"; echo "hierarchy -top $m; proc; delete */t:\$print */t:\$check"
    # (the new ports go first, so that no register takes its name from one)
    for x in $no; do echo "delete -port $m/$x"; done; echo "cd $m"; for x in $ni; do echo "delete -input $x"; done; echo "cd .."
    echo "flatten; opt -full; memory -nomap; $mm opt -full; async2sync; opt_clean -purge; rename $m gate; design -stash gate"
    echo "design -copy-from gold -as gold gold; design -copy-from gate -as gate gate; equiv_make gold gate eq; hierarchy -top eq; opt_clean; delete eq/t:\$mem_v2; equiv_struct; equiv_simple -undef; equiv_induct -undef $([ "$1" = 1 ] && echo "-seq 1"); equiv_status"; } > "$t.ys"
  timeout 900 "$Y" -q -l "$t.log" "$t.ys" > "$t.out" 2>&1
  local r; r=$(grep -hE "Of those cells|ERROR" "$t.log" "$t.out" | sort -u | head -2 | cut -c1-150 | tr '\n' ' ')
  if [ "$lq" = 0 ]; then case "$r" in *"and 0 are unproven"*) echo "ok   $m off: $r";; *) echo "BAD  $m off: $r"; bad=1;; esac
  else case "$r" in *"and 0 are unproven"*|*ERROR*|"") echo "BAD  $m on: $r"; bad=1;; *) echo "ok   $m on is another: $r";; esac; fi; }
dma() { one sys_dma rtl/sys/sys_dma.sv "-G FAST=1 -G FILL1=1 -G UALL=1 -G PAIR=1 -G RDL=1 -G RST=1 -G CLR=1 -G NXT=1 -G P7F=1 -G HBN=1 -G HBM=$1" "m_run m_pend" "" "$1"; }
vid() { one nds_video rtl/pocket/nds_video.sv "-G X230=1 -G ROOM=1 -G VID2X=1 -G S21=1 -G STK_FLIP=1 -G FF=1 -G NOLEAD=1" "px_full" "px_swap" "$1"; }
xs() { one nds_l3d_xscroll rtl/ds/nds_l3d_xscroll.sv "-G LN=1" "xo" "xi" "$1"; }
# nds_disp with the 2D engine, at the card's settings (as tb.sv; the memories whole)
# (its control: a change in the common part, planted in the new side, which must not be proven)
disp() {
  local lq=0 t=$O/disp.$1 x r f p="-G X230=1 -G LBX=1 -G OMQ=1 -G PRQ=1 -G RPR=1 -G WYR=1 -G LNC=1 -G SWR=1 -G WXR=1 -G PALH=3 -G GLF=1 -G RMP=1 -G ORW=1 -G OBW=1 -G HBD=1 -G VCM=1 -G HBE=1 -G AR_RAM=1 -G OAM_CPU=1 -G WST_RF=1 -G TEX_IDXW=8 -G MOSAIC=1 -G CAPTURE=1 -G TAG_MLAB=1 -G HURRY_AT=1 -G CBD=1 -G SZR=1 -G CBQ=1 -G PFN=1 -G OTEX_IDXW=8 -G OPFT=1 -G CFL=1 -G THASH=5 -G EHASH=1 -G WSPLIT=3 -G VRL=16 -G WH_RAM=1 -G WYZ=1 -G PRD=1 -G RDZ=1"
  for x in gold:$old gate:.; do mkdir -p "$t.${x%%:*}"; for f in gpu2d/gpu2d_pkg gpu2d/gpu2d_ram gpu2d/gpu2d_cache gpu2d/gpu2d_bg gpu2d/gpu2d_obj gpu2d/gpu2d ds/nds_ram ds/nds_dsp_add ds/nds_dsp_add2 ds/nds_disp_refs ds/nds_disp sys/sys_ram; do
    sed 's/\$error(/$display(/; s/\$fatal(1, /$display(/; s/\$fatal;/$display("");/' "${x#*:}/rtl/$f.sv" > "$t.${x%%:*}/${f##*/}.sv"; done; done
  [ "$1" = 1 ] && { sed 's/q <= s_draw ? Q_LOAD : LQ || q_late || X230/q <= s_draw ? Q_LOAD : LQ || X230/' "$t.gate/nds_disp.sv" > "$t.gate/x.sv"; cmp -s "$t.gate/x.sv" "$t.gate/nds_disp.sv" && echo "BAD  nothing planted"; mv "$t.gate/x.sv" "$t.gate/nds_disp.sv"; }
  l() { for f in gpu2d_pkg nds_ram gpu2d_ram gpu2d_cache gpu2d_bg gpu2d_obj gpu2d nds_dsp_add nds_dsp_add2 nds_disp_refs sys_ram nds_disp; do echo -n "$t.$1/$f.sv "; done; }
  { echo "plugin -i slang"; echo "read_slang -DSYNTHESIS --top nds_disp --allow-use-before-declare $p $(l gold)"; echo "hierarchy -top nds_disp; proc; delete */t:\$print */t:\$check; flatten; opt -full; memory -nomap; memory_map -rom-only; opt -full; async2sync; opt_clean -purge; rename nds_disp gold; design -stash gold"
    echo "read_slang -DSYNTHESIS --top nds_disp --allow-use-before-declare $p -G LQ=$lq $(l gate)"; echo "hierarchy -top nds_disp; proc; delete */t:\$print */t:\$check"
    for x in px_swap l3d_x dma_hblank_m; do echo "delete -port nds_disp/$x"; done; echo "cd nds_disp"; for x in x3d dma_m_run dma_m_pend vwb_busy px_full swap l3d_next ff_on; do echo "delete -input $x"; done; echo "cd .."
    echo "flatten; opt -full; memory -nomap; memory_map -rom-only; opt -full; async2sync; opt_clean -purge; rename nds_disp gate; design -stash gate"
    echo "design -copy-from gold -as gold gold; design -copy-from gate -as gate gate; equiv_make gold gate eq; hierarchy -top eq; opt_clean; delete eq/t:\\\$mem_v2; equiv_struct; equiv_simple -undef; equiv_induct -undef $([ "$1" = 1 ] && echo "-seq 1"); equiv_status"; } > "$t.ys"
  timeout 1500 "$Y" -q -l "$t.log" "$t.ys" > "$t.out" 2>&1
  r=$(grep -hE "Of those cells|ERROR" "$t.log" "$t.out" | sort -u | head -2 | cut -c1-170 | tr '\n' ' ')
  if [ "$1" = 0 ]; then case "$r" in *"and 0 are unproven"*) echo "ok   nds_disp and the 2D engine off: $r";; *) echo "BAD  nds_disp and the 2D engine off: $r"; bad=1;; esac
  else case "$r" in *"and 0 are unproven"*|*ERROR*|"") echo "BAD  nds_disp with a planted change: $r"; bad=1;; *) echo "ok   nds_disp with a planted change isn't proven: $r";; esac; fi; }
for u in ${2:-disp dma vid xs}; do if [ -n "${3:-}" ]; then $u 1; else $u 0; $u 1; fi; done
exit $bad
