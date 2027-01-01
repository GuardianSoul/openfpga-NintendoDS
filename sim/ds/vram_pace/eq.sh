#!/bin/bash
# sim/ds/vram_pace/eq.sh [OLD_REF]   arm9_mem with VPA and VDW off against OLD_REF's, the card's parameters: yosys, by induction, unbounded, every
# register and output. Each switch on must leave points unproven (the check can see it). The RAMs are ds_pace/ram_stub.sv's in both
set -u; cd "$(dirname "$0")/../../.."; O=build/vram_pace/eq; mkdir -p $O; old=${1:-206a5cd55}
Y=${YOSYS:-build/tools/oss-cad-suite/bin/yosys}; bad=0
D="rtl/arm/arm_pkg.sv rtl/arm/arm_regfile.sv rtl/arm/arm_mul.sv rtl/arm/arm_thumb.sv sim/ds/ds_pace/ram_stub.sv"
git show "$old:rtl/arm/arm9_mem.sv" > $O/old.sv; cp rtl/arm/arm9_mem.sv $O/new.sv; sed -i 's/\$error(/$display(/; s/\$fatal(1, /$display(/' $O/old.sv $O/new.sv
# (the port list differs by v_ph and v_bn: the same two inputs, unused, in the old copy)
sed -i 's/^  input  logic        b_ack,$/&\n  input  logic        v_ph,\n  input  logic [2:0]  v_bn,/' $O/old.sv; [ $(grep -c "v_bn," $O/old.sv) = 1 ] || { echo "no b_ack line"; exit 1; }
for v in old new; do { [ $v = old ] && git show "$old:rtl/arm/arm9_ram.sv" || cat rtl/arm/arm9_ram.sv; } | sed -n '/^module arm9_itag3/,/^endmodule/p' | sed 's/\$error(/$display(/' > $O/${v}_itag3.sv; done
P="VPC=3 DS5=1 FWE=1 IFW=1 WBB=1 WB10=1 RRG=1 TMX=1 RMK=1 SBF=1 FTG=1 WCB=1 STF=1 DOK=1 N8R=1 RG2=1 DE3=1 CMOK=1 REQ1=1 RBS=1 RDP=7 PACE=15 WAYS=4 IWAYS=4 BURST=1 SLOW=1 A9C_RETURN=1 EVB=1 EVBW=0 EARLYD=1 OPT=1711268835 XD=0 XI=0"
eq() {  # TAG want(0: equal, 1: must differ) [more parameters of the new version]
  local pre='proc; delete */t:$print */t:$check; flatten; opt -full; memory -nomap; memory_map; opt -full; async2sync; opt_clean -purge' sl="read_slang --top arm9_mem --allow-use-before-declare" p q x
  p=$(for x in $P; do echo -n "-G $x "; done); q=$p; for x in "${@:3}"; do q="$q -G $x"; done
  printf '%s\n' "plugin -i slang" "$sl $p $D $O/old_itag3.sv $O/old.sv" "hierarchy -top arm9_mem; $pre" "rename arm9_mem gold" "design -stash gold" "$sl $q $D $O/new_itag3.sv $O/new.sv" "hierarchy -top arm9_mem; $pre" "rename arm9_mem gate" "design -stash gate" \
    "design -copy-from gold -as gold gold" "design -copy-from gate -as gate gate" "equiv_make gold gate eq" "hierarchy -top eq" "opt_clean" "equiv_struct" "equiv_simple -undef" "equiv_struct" "equiv_induct -undef" "equiv_status" > $O/$1.ys
  timeout ${T:-3000} nice -n 10 "$Y" -q -l $O/$1.log $O/$1.ys > $O/$1.out 2>&1; local rc=$? r u
  r=$(grep -hE "Of those cells|Found a total of" $O/$1.log | tail -1); u=$(sed -nE 's/.* ([0-9]+) (are )?unproven.*/\1/p' <<< "$r")
  if [ $rc != 0 ] || [ -z "$u" ]; then echo "$1: ERROR rc $rc $(grep -h ERROR $O/$1.log $O/$1.out | head -1)"; bad=1; return; fi
  if { [ "$2" = 0 ] && [ "$u" = 0 ]; } || { [ "$2" = 1 ] && [ "$u" != 0 ]; }; then echo "$1: ok   $r"; else echo "$1: FAIL $r"; bad=1; fi
}
for t in ${ONLY:-off vpa vdw}; do case $t in off) eq off 0;; vpa) eq vpa 1 VPA=1;; vdw) eq vdw 1 VDW=1;; esac; done
[ $bad = 0 ] && echo PASS || { echo FAIL; exit 1; }
