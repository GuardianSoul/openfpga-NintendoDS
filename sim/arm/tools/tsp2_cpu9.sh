#!/usr/bin/env bash
# The ARM9's timing-only switches 8-128 (arm_cpu CPU_TM 255, docs/results/tsp2-cpu-20261223) against the source before them with
# CPU_TM 7, both with the card's settings and area cuts: random programs, every test program clock by clock, and one planted bug
# per switch.   tsp2_cpu9.sh [REF]      ONLY=main | mut: one half
set -uo pipefail
cd "$(dirname "$0")/../../.."; ref=${1:-88b541d52}; CL=sim/arm/tools/cyc_lockstep.py; T=build/cyc_lockstep; C="-GA9_CUT=15 -GA7_MULH=1"; bad=0
rnd() { local g r=0 o; for g in ldwb lmul req1 call; do o=$(GEN=$g LMUL_REF=$T/ts2_ref/obj/Vtb_arm bash sim/arm/tools/ldwb_test.sh $T/ts2_ref/obj/Vtb_arm $T/$1/obj/Vtb_arm $2) || r=1; tail -4 <<< "$o" | cut -c1-200
  awk '/clocks/ {exit $(NF-2) != $NF}' <<< "$o" || { echo "$g: other clocks"; r=1; }; done; return $r; }
say() { [ "$2" = "$3" ] && echo "ok $1: $2" || { echo "WRONG $1: $2 (wanted $3)"; bad=1; }; }
[ -x $T/ts2_ref/obj/Vtb_arm ] || OVR=tb_arm OVR_DIR=$PWD/sim/arm python3 $CL build ts2_ref $ref lsq $C -GCPU_TM=7 || exit 2
if [ "${ONLY:-main}" = main ]; then
python3 $CL build ts2_on work lsq $C -GCPU_TM=255 || exit 2
rnd ts2_on 60 && r=pass || r=fail; say random $r pass
python3 $CL run ts2_ref | tail -2; python3 $CL run ts2_on | tail -2; echo "traces: $(ls $T/ts2_on/t | wc -l)"
python3 $CL diff ts2_ref ts2_on | tail -5; [ ${PIPESTATUS[0]} = 0 ] && r=pass || r=fail; say programs $r pass
fi
if [ "${ONLY:-mut}" = mut ]; then
for m in ${MUTS:-ARM9_BLT_MUT ARM9M_RMK_MUT ARM9M_SBF_MUT ARM9_OHB_MUT ARM9M_FTG_MUT}; do
  python3 $CL build ts2_$m work lsq $C -GCPU_TM=255 +define+$m || exit 2
  rnd ts2_$m 20 && r=pass || r=fail; say $m $r fail; rm -rf ${T:?}/ts2_$m
done
fi
[ $bad = 0 ] && echo "ALL AS EXPECTED" || echo WRONG; exit $bad
