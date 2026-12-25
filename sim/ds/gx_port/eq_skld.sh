#!/bin/bash
# sim/ds/gx_port/eq_skld.sh [OLD_REF]   nds_gpu3d whose GX port's skid loads its word in every clock without one in it, against OLD_REF's nds_gpu3d
# (yosys, by induction, unbounded), register by register, output by output and at every input of the units inside, which stay outside the proof
# (the geometry, the raster, the polygon store, the caches, the ring: what they answer is any value, the same on both sides).
# Taken as given: the fabric hands a word over only with dx_ready (its dx_valid is S_GO && ugw && dx_ready; nds_gpu3d checks it in every simulation).
# The skid's word is compared where it is read (sk_used: with sk_v). Then a planted bug, GX_SKLD_MUT (the next word loads over one that waits), which
# must leave points unproven. The parameters: all 154 of NDSPlay086's nds_gpu3d as Quartus elaborated them.
# PAR="NAME=VALUE ...": others.
set -u; cd "$(dirname "$0")/../../.."; O=build/gx_skld; mkdir -p $O; old=${1:-e7c82026e}
Y=${YOSYS:-build/tools/oss-cad-suite/bin/yosys}; bad=0
dep="rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/ds/nds_ram.sv rtl/gpu3d/gpu3d_ram.sv $(ls rtl/gpu3d/*.sv | grep -v gpu3d_ram.sv | tr '\n' ' ') rtl/ds/nds_lcache.sv rtl/ds/nds_g3d_store.sv rtl/ds/nds_g3d_ring.sv rtl/ds/nds_g3d_ring_deadline.sv"
OUT="gpu3d_geom gpu3d_raster nds_g3d_store nds_g3d_onchip nds_g3d_tcp nds_g3d_cache2 nds_g3d_cache nds_g3d_ring g3d_rdlines nds_sdp_ram gpu3d_ram"
git show "$old:rtl/ds/nds_gpu3d.sv" > $O/old.sv; cp rtl/ds/nds_gpu3d.sv $O/new.sv
for v in old new; do
  python3 - $O/$v.sv <<'P'
import re,sys
s=open(sys.argv[1]).read(); a=s.index('module nds_gpu3d'); e=s.index('\nendmodule',a); m=s[a:e]
m,n=re.subn(r'(input\s+logic\s+)dx_valid,',r'\1dx_valid_i,',m,count=1); assert n==1
i=m.index(');\n    // ------------------------------------------------------------------ I/O')
m=m[:i+3]+"    wire dx_valid = dx_valid_i && dx_ready;                    // (eq_skld.sh: the port's contract)\n"+m[i+3:]
m+="\n    (* keep *) wire [64:0] sk_used = {65{sk_v}} & {sk_be, sk_addr, sk_wdata, sk_pre};"
s=s[:a]+m+s[e:]; s=s.replace('`ifndef ALTERA_RESERVED_QIS','`ifdef EQ_SKLD_NEVER')      # (the simulation's checks and statistics, which Quartus does not see either)
s=re.sub(r'(?s)// synthesis translate_off.*?// synthesis translate_on','',s); s=re.sub(r'\$error\(',r'$display(',s); s=re.sub(r'\$fatal\(1, ',r'$display(',s); open(sys.argv[1],'w').write(s)
P
done
sed -i -E 's/\bsk_(be|addr|wdata|pre)\b/skn_\1/g' $O/new.sv        # (their own names, so that they aren't paired where nobody reads them)
eq() {  # TAG want(0: equal, 1: must differ) PARAMETERS [DEFINE]
  local sl='read_slang -DSYNTHESIS --top nds_gpu3d --allow-use-before-declare' p m ev=; p=$(for x in $3; do echo -n "-G $x "; done)
  for m in $OUT; do sl="$sl --blackboxed-module $m"; ev="$ev t:*$m*"; done
  local pre="hierarchy -top nds_gpu3d; proc; delete */t:\$print */t:\$check; flatten; opt -full; memory -nomap; memory_map; opt -full; async2sync; opt_clean -purge; expose w:sk_used; expose -evert$ev; opt_clean -purge"
  printf '%s\n' "plugin -i slang" "$sl $p $dep $O/old.sv" "$pre" "rename nds_gpu3d gold" "design -stash gold" "$sl $p ${4:+-D$4} $dep $O/new.sv" "$pre" "rename nds_gpu3d gate" "design -stash gate" \
    "design -copy-from gold -as gold gold" "design -copy-from gate -as gate gate" "equiv_make gold gate eq" "hierarchy -top eq" "opt_clean" "equiv_struct" "equiv_simple -undef" \
    "equiv_struct" "equiv_induct -undef" "equiv_status" > $O/$1.ys
  timeout 1500 nice -n 10 "$Y" -q -l $O/$1.log $O/$1.ys > $O/$1.out 2>&1; local rc=$? r u
  r=$(grep -hE "Of those cells|Found a total of" $O/$1.log | tail -1); u=$(sed -nE 's/.* ([0-9]+) (are )?unproven.*/\1/p' <<< "$r")
  if [ $rc != 0 ] || [ -z "$u" ]; then echo "$1: ERROR rc $rc $(grep -h ERROR $O/$1.log $O/$1.out | head -1)"; bad=1; return; fi
  if { [ "$2" = 0 ] && [ "$u" = 0 ]; } || { [ "$2" = 1 ] && [ "$u" != 0 ]; }; then echo "$1: ok   $r"; else echo "$1: FAIL $r"; bad=1; fi
}
all="RING3=0 RAM_MOVE=256 PW=10 VW=11 RB=3 TL=10 PL=8 EXT_STORE=1 TC_FAST=0 TC_MIF2=0 TC_WAYS=1 TC_V2W=3 TC_V2=1 TC_PSCAN=1 TC_CWF=0 RFGI=1 
  RAHD=1 RFENCE=1 TC_SK=0 TC_NRU=0 TC_HB=0 PC_HB=0 TC_NF=2 TCP=1 TCP2=1 TCPF=1 TXD=5 TSP=1 TSR=7 TSP3=1 TSP2=1 NP5=1 EQT=32 EQP=16 EQW=5 
  EQWP=5 PXD=5 FPSKIP=1 TRU=0 TRUL=1 FPCLR=1 YLIM2=1 LLR=0 RPRI=1 NDQ=1 WYLD=1 NX2=0 RH_AT=2800 TR3=1 NXB=0 VREG=1 DSHARE=0 LB2=0 LB1=1 
  EDEPTH=1 LOV=1 EDIV4=0 SPO=0 SPO_SL=3 SPOG=0 SPOG_N=2 EDGE2=0 EP2=1 FDB=1 RING=1 RESTART=1 FEAT_AA=1 FEAT_TOON=1 FEAT_FOG=1 FEAT_ATEST=1 
  FEAT_EDGE=1 FEAT_REAR=1 FEAT_SHADOW=1 FEAT_LOWER=1 GX_USORT=1 GX_LUNIT=1 GX_VFIN=2 GX_FF=1 GX_PAR=3 STORE_SD=0 GX_SPILL=0 GX_SPLEAN=1 
  GX_GATH16=1 GX_FFVTX=1 GX_EAW=10 GX_TC1=1 GX_RF_PUMP=1 GX_BEGF=1 GX_FBS=1 GX_LPIPE=1 GX_LSTATE=1 GX_MXF=1 GX_BEGS=1 GX_VMM=1 GX_CLU=1 
  GX_DSCOST=1 GX_DSCNT=1 GX_CULU=1 GX_TG3=1 GX_LFU=1 GX_M32=1 GX_CUL1=1 GX_CLU1=1 GX_LVO=1 GX_SRCH1=1 GX_TXW=1 GX_MTF=1 GX_NALU=1 GX_DSA=1 
  GX_TGN=1 GX_MXH=1 GX_MPC=1 GX_FWT=1 GX_HC0R=1 GX_VPE=1 GX_CWR=1 GX_PWS=1 GX_APA=1 GX_CWN=1 GX_LTM=1 GX_LFP=1 GX_C0R=1 GX_RFA2=1 GX_BSYE=1 
  GX_PFM=1 GX_EPV=1 GX_RF_W2=1 GX_FUSD=0 GX_FUZS=1 GX_FUBG=1 GX_MS=1 GX_SPLIT=1 GX_ENGM10K=1 VYS_M10K=0 GX_SPAW=16 GX_NOGAP=1 GX_EFLOOR=1 
  GX_SKID2=1 GX_GLD=1 IO_CR=1 DX_SKID=0 PUMP=1 SWHOLD=1 SWPC=1 LMARK=0 SSL=9 SCL=10 SWQAW=6 SURG=1 SBW=3 SORDX=1 SFLINK=1 SDROP=1 RLEAD=192"
C=${PAR:-$all}
eq card 0 "$C"
eq mut  1 "$C" GX_SKLD_MUT
[ $bad = 0 ] && echo PASS || { echo FAIL; exit 1; }
