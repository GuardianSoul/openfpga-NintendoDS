#!/usr/bin/env bash
# The ARM9's timing-only switch (arm_cpu CPU_TM 3, docs/results/tsp-cpu-20261223) against the source before it, both with the
# card's settings and area cuts: random programs, every test program clock by clock, and three planted bugs.   tsp_cpu9.sh [REF]
set -uo pipefail
cd "$(dirname "$0")/../../.."; ref=${1:-17275ef7d}; CL=sim/arm/tools/cyc_lockstep.py; T=build/cyc_lockstep; C="-GA9_CUT=15 -GA7_MULH=1"; bad=0
rnd() { local g r=0; for g in ldwb lmul req1 call; do GEN=$g LMUL_REF=$T/tsp_ref/obj/Vtb_arm bash sim/arm/tools/ldwb_test.sh $T/tsp_ref/obj/Vtb_arm $T/$1/obj/Vtb_arm $2 || r=1; done; return $r; }
say() { [ "$2" = "$3" ] && echo "ok $1: $2" || { echo "WRONG $1: $2 (wanted $3)"; bad=1; }; }
O=build/tsp_tb; mkdir -p $O; sed 's/parameter int CPU_TM = 0, //; s/\.CPU_TM(CPU_TM), //' sim/arm/tb_arm.sv > $O/tb_arm.sv   # (this bench on the source before: it has no CPU_TM)
OVR=tb_arm OVR_DIR=$PWD/$O python3 $CL build tsp_ref $ref lsq $C && python3 $CL build tsp_on work lsq $C -GCPU_TM=7 || exit 2
rnd tsp_on 60 && r=pass || r=fail; say random $r pass
python3 $CL run tsp_ref | tail -2; python3 $CL run tsp_on | tail -2; echo "traces: $(ls $T/tsp_on/t | wc -l)"
python3 $CL diff tsp_ref tsp_on && r=pass || r=fail; say programs $r pass
for m in ARM9_TWBM_MUT ARM9_OHA_MUT ARM9M_XWI_MUT; do
  python3 $CL build tsp_$m work lsq $C -GCPU_TM=7 +define+$m || exit 2
  rnd tsp_$m 20 && r=pass || r=fail; say $m $r fail; rm -rf ${T:?}/tsp_$m
done
[ $bad = 0 ] && echo "ALL AS EXPECTED" || echo WRONG; exit $bad
