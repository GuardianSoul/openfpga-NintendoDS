#!/bin/bash
# sim/ds/ds_pace/eq.sh [OLD_REF]   The DS-pace switches off (nds_fabric DMA_PACE 1, arm9_mem VPC 0, arm9_core STS 0) against OLD_REF's nds_fabric,
# arm9_mem and arm9_core with the card's parameters: yosys, by induction, unbounded, every register and output. Each with its switch on must leave
# points unproven (the check can see it). arm9_mem's RAMs are ram_stub.sv's in both, arm9_itag3 around them is each
# version's own. ONLY="fab mem core dma"; OFF=1: the fabric's switch-on run left out (it takes long)
set -u; cd "$(dirname "$0")/../../.."; O=build/ds_pace/eq; mkdir -p $O; old=${1:-c9fb5b712}
Y=${YOSYS:-build/tools/oss-cad-suite/bin/yosys}; bad=0
rdep="rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/ds/nds_ram.sv rtl/sys/sys_ram.sv rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv"
adep="rtl/arm/arm_pkg.sv rtl/arm/arm_regfile.sv rtl/arm/arm_mul.sv rtl/arm/arm_thumb.sv sim/ds/ds_pace/ram_stub.sv"
for m in ds/nds_fabric arm/arm9_mem arm/arm9_core sys/sys_dma; do b=${m#*/}; git show "$old:rtl/$m.sv" > $O/old_$b.sv; cp rtl/$m.sv $O/new_$b.sv
  sed -i 's/\$error(/$display(/; s/\$fatal(1, /$display(/' $O/old_$b.sv $O/new_$b.sv; done
for v in old new; do { [ $v = old ] && git show "$old:rtl/arm/arm9_ram.sv" || cat rtl/arm/arm9_ram.sv; } | sed -n '/^module arm9_itag3/,/^endmodule/p' | sed 's/\$error(/$display(/' > $O/${v}_itag3.sv; done
# arm9_mem's write buffer pointers have a bit more since WB10, so they are not paired by name: a wire of the three bits both use, in both copies
for v in old new; do sed -i -E 's/^(  logic \[[23]:0\]  wb_rp, wb_wp;.*)$/\1\n  (* keep *) wire [2:0] wb_rp3 = wb_rp[2:0], wb_wp3 = wb_wp[2:0];/' $O/${v}_arm9_mem.sv; [ $(grep -c wb_rp3 $O/${v}_arm9_mem.sv) = 1 ] || { echo "no pointers in ${v}_arm9_mem"; exit 1; }; done
# arm9_core uses b_ev and b_ao (declared further down, among simulation checks; Quartus reads that part) above them: declared first, and that part kept
for v in old new; do python3 - $O/${v}_arm9_core.sv <<'P'
import sys
s = open(sys.argv[1]).read(); g = "`ifndef SYNTHESIS\n  // simulation: b_v as E's uop saw it"; d = "  logic b_ev;\n  logic [4:0] b_ao; "; f = "  function automatic logic [31:0] fwd("
assert s.count(g) == s.count(d) == s.count(f) == 1
s = s.replace(g, g.replace("SYNTHESIS", "NEVER_SET")).replace(d, "  ").replace(f, d + "\n" + f)
open(sys.argv[1], "w").write(s)
P
done
eq() {  # TAG want(0: equal, 1: must differ) TOP DEPS PARAMETERS [the new version's PARAMETERS on top]
  local pre='proc; delete */t:$print */t:$check; flatten; opt -full; memory -nomap; memory_map; opt -full; async2sync; opt_clean -purge'
  local sl="read_slang --top $3 --allow-use-before-declare" p q; p=$(for x in $5; do echo -n "-G $x "; done); q=$p; [ -z "${6:-}" ] || q="$(sed -E "s/-G ${6%=*}=[0-9]+ //" <<< "$p")-G $6 "
  # an input only the new version has: tied to 0
  local np=""; if [ $3 = nds_fabric ] && ! grep -q dm_b9 $O/old_$3.sv; then np="cd gate; delete -input dm_b9; connect -set dm_b9 1'0; cd .."; fi
  if [ $3 = nds_fabric ] && ! grep -q dm_dfix $O/old_$3.sv; then np="$np
cd gate; delete -input dm_dfix; connect -set dm_dfix 1'$([ "${6:-}" = DMA_RUN=1 ] && echo 1 || echo 0); cd .."; fi
  if [ $3 = sys_dma ] && ! grep -q m_dfix $O/old_$3.sv; then np="delete -port gate/m_dfix"; fi
  if [ $3 = sys_dma ] && ! grep -q trig9_now $O/old_$3.sv; then np="cd gate; delete -input trig9_now prio7; connect -set trig9_now 1'0; connect -set prio7 1'0; cd .."; fi
  printf '%s\n' "plugin -i slang" "$sl $p $4 $O/old_itag3.sv $O/old_$3.sv" "hierarchy -top $3; $pre" "rename $3 gold" "design -stash gold" "$sl $q $4 $O/new_itag3.sv $O/new_$3.sv" "hierarchy -top $3; $pre" "rename $3 gate" "$np" "design -stash gate" \
    "design -copy-from gold -as gold gold" "design -copy-from gate -as gate gate" "equiv_make gold gate eq" "hierarchy -top eq" "opt_clean" "equiv_struct" "equiv_simple -undef" \
    "equiv_struct" "equiv_induct -undef" "equiv_status" > $O/$1.ys
  timeout 3000 nice -n 10 "$Y" -q -l $O/$1.log $O/$1.ys > $O/$1.out 2>&1; local rc=$? r u
  r=$(grep -hE "Of those cells|Found a total of" $O/$1.log | tail -1); u=$(sed -nE 's/.* ([0-9]+) (are )?unproven.*/\1/p' <<< "$r")
  if [ $rc != 0 ] || [ -z "$u" ]; then echo "$1: ERROR rc $rc $(grep -h ERROR $O/$1.log $O/$1.out | head -1)"; bad=1; return; fi
  if { [ "$2" = 0 ] && [ "$u" = 0 ]; } || { [ "$2" = 1 ] && [ "$u" != 0 ]; }; then echo "$1: ok   $r"; else echo "$1: FAIL $r"; bad=1; fi
}
F="OAM_SHARE=1 BOOT_SRAM=1 MR_BLOCK=1 A9_BW=0 A7_FIRST=0 A7_IO=1 DMA_FAST=1 DMA_RA=1 DMA_B8=1 DMA_B16=1 DMA_PACE=1 DMA_PCR=24 DMA_PACE_GX=34 DMA_GX=3 A9_CWF=1 DMA_PW=1 BLK_ST=3 DMA_WG=1 A9_WG=7 PO_WD=1 GSEL=1 UGO=1 IOHQ=1 FQ3=1 UGA=1 ACKQ=1 DMA_IOF=5 SS_Q=1 SQ_T=1 SS_FRO=1 RDZ=1 GX_REL=1 SN_FIRST=1 DMA_PMM=0 DMA_PMM16=0 DMA_RAW=1 DMA_VRP=5 DMA_UALL=1 CHEATS=1 GBA_SLOT=1 RA_ADD1=1 SQ_M10K=0 PWSD=1"
# SET=109: the fabric with NDSPlay109's parameters, and DMA_PACE bit 6 as the switch
fon="DMA_PACE=3"; [ "${SET:-}" != 109 ] || { F=$(sed -e 's/DMA_PACE=1 /DMA_PACE=31 /; s/DMA_PACE_GX=34/DMA_PACE_GX=33/; s/BLK_ST=3 /BLK_ST=63 /; s/A9_WG=7/A9_WG=15/; s/DMA_VRP=5/DMA_VRP=7/; s/DMA_PMM=0 DMA_PMM16=0/DMA_PMM=36 A7_CL=1/' <<< "$F"); fon="DMA_PACE=95"; }
# SET=snfr: the same with DMA_PACE 95, and SN_FIRST bit 1 as the switch (OLD_REF 8151035626; its two-bit sd_st gets the third bit, unused, to be paired by name)
if [ "${SET:-}" = snfr ]; then F=$(sed -e 's/DMA_PACE=1 /DMA_PACE=95 /; s/DMA_PACE_GX=34/DMA_PACE_GX=33/; s/BLK_ST=3 /BLK_ST=63 /; s/A9_WG=7/A9_WG=15/; s/DMA_VRP=5/DMA_VRP=7/; s/DMA_PMM=0 DMA_PMM16=0/DMA_PMM=36 A7_CL=1/' <<< "$F"); fon="SN_FIRST=3"
  sed -i 's/enum logic \[1:0\] { SD_IDLE,/enum logic [2:0] { SD_IDLE,/' $O/old_nds_fabric.sv; grep -q 'logic \[2:0\] { SD_IDLE' $O/old_nds_fabric.sv || exit 1; fi
# SET=109b: 109 at 081db6205; its switch here is DMA_A7
[ "${SET:-}" != 109b ] || { F=$(sed -e 's/DMA_PACE=1 /DMA_PACE=95 /; s/DMA_PACE_GX=34/DMA_PACE_GX=33/; s/BLK_ST=3 /BLK_ST=63 /; s/A9_WG=7/A9_WG=15/; s/DMA_VRP=5/DMA_VRP=7/; s/SN_FIRST=1/SN_FIRST=3/; s/DMA_PMM=0 DMA_PMM16=0/DMA_PMM=36 A7_CL=1 A7_BH=1 PWL=1/' <<< "$F"); fon="DMA_A7=3"; }
# SET=112: 109b with NDSPlay112's DMA_A7 and NM; its switch here is DMA_RUN (docs/results/dma-ds2-20261231)
[ "${SET:-}" != 112 ] || { F=$(sed -e 's/DMA_PACE=1 /DMA_PACE=95 /; s/DMA_PACE_GX=34/DMA_PACE_GX=33/; s/BLK_ST=3 /BLK_ST=63 /; s/A9_WG=7/A9_WG=15/; s/DMA_VRP=5/DMA_VRP=7/; s/SN_FIRST=1/SN_FIRST=3/; s/DMA_PMM=0 DMA_PMM16=0/DMA_PMM=36 A7_CL=1 A7_BH=1 PWL=1 DMA_A7=1 NM=3/' <<< "$F"); fon="DMA_RUN=1"; }
# SET=113: the same with NDSPlay113's DMA_A7 and DMA_RUN; its switch here is BLK_ST bit 5 (em)
[ "${SET:-}" != 113 ] || { F=$(sed -e 's/DMA_PACE=1 /DMA_PACE=95 /; s/DMA_PACE_GX=34/DMA_PACE_GX=33/; s/BLK_ST=3 /BLK_ST=63 /; s/A9_WG=7/A9_WG=15/; s/DMA_VRP=5/DMA_VRP=7/; s/SN_FIRST=1/SN_FIRST=3/; s/DMA_PMM=0 DMA_PMM16=0/DMA_PMM=36 A7_CL=1 A7_BH=1 PWL=1 DMA_A7=3 DMA_RUN=1 NM=3/' <<< "$F"); fon="BLK_ST=31"; }
D="FAST=1 FILL1=1 UALL=1 PAIR=1 HBA=0 RDL=1${DMORE:+ $DMORE}"      # DMORE: more of sys_dma's, both sides; DON: the switch that must differ
M="WBB=1 TMX=1 RMK=1 SBF=1 FTG=1 WCB=1 STF=1 DOK=1 N8R=1 RG2=1 DE3=1 CMOK=1 REQ1=1 RBS=1 RDP=7 PACE=0 WAYS=2 IWAYS=4 BURST=1 SLOW=1 A9C_RETURN=1 EVB=1 EVBW=0 EARLYD=1 OPT=1711268835 XD=1 XI=1"
C="SHA=0 STL=0 TMX=1 BLT=1 OHB=1 VIS=1 ROT=1 FLR=1 BAE=1 SPS=1 RSC=1 TLX=1 BRL=1 BTG=1 SLC=1 REQ1=1 MULH=1 BLK1=3 BB=1"
for t in ${ONLY:-fab mem core}; do case $t in
  fab)  eq fab_off 0 nds_fabric "$rdep" "$F"; [ -n "${OFF:-}" ] || eq fab_on 1 nds_fabric "$rdep" "$F" "$fon";;
  mem)  eq mem_off 0 arm9_mem "$adep" "$M"; eq mem_on 1 arm9_mem "$adep" "$M" "VPC=3"; eq mem_wb10 1 arm9_mem "$adep" "$M" "WB10=1"; eq mem_rrg 1 arm9_mem "$adep" "$M" "RRG=1";;
  dma)  eq dma_off 0 sys_dma "$rdep" "$D"; eq dma_on 1 sys_dma "$rdep" "$D" "${DON:-RST=1}";;
  core) eq core_off 0 arm9_core "$adep" "$C"; eq core_on 1 arm9_core "$adep" "$C" "STS=1";; esac; done
[ $bad = 0 ] && echo PASS || { echo FAIL; exit 1; }
