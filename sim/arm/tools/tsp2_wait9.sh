#!/usr/bin/env bash
# CPU_TM 8-128 again (tsp2_cpu9.sh) where they could differ: a bus that answers after a random wait, pauses inside blocks and hides
# its early notice, and the regions' borders right after their registers are written (gen_rgn.py). All bits, each bit alone beside 7,
# and the region masks' planted bug.   tsp2_wait9.sh [REF]
set -uo pipefail
cd "$(dirname "$0")/../../.."; ref=${1:-88b541d52}; CL=sim/arm/tools/cyc_lockstep.py; T=build/cyc_lockstep; C="-GA9_CUT=15 -GA7_MULH=1"; bad=0
P=("+blat=0 +brnd=9 +bgap=35 +npre=30" "+blat=2 +brnd=25 +bgap=10 +npre=50 +bfab=1" "+blat=1 +bgap=60")
one() { local o r=0; o=$(GEN=$2 bash sim/arm/tools/ldwb_test.sh $T/tw_ref/obj/Vtb_arm $T/$1/obj/Vtb_arm $3 ${4:-}) || r=1; tail -4 <<< "$o" | cut -c1-200
  awk '/clocks/ {exit $(NF-2) != $NF}' <<< "$o" || { echo "$2: other clocks"; r=1; }; return $r; }
all() { local g p r=0; one $1 rgn $2 || r=1; for p in "${P[@]:0:$3}"; do echo "  $p"; for g in rgn ldwb req1 call tbl; do one $1 $g $2 "$p" || r=1; done; done; return $r; }
say() { [ "$2" = "$3" ] && echo "ok $1: $2" || { echo "WRONG $1: $2 (wanted $3)"; bad=1; }; }
OVR=tb_arm OVR_DIR=$PWD/sim/arm python3 $CL build tw_ref $ref lsq $C -GCPU_TM=7 || exit 2
python3 $CL build tw_all work lsq $C -GCPU_TM=255 || exit 2
one tw_all rgn 200 && r=pass || r=fail; say regions $r pass
all tw_all 40 3 && r=pass || r=fail; say waits $r pass
python3 $CL build tw_m work lsq $C -GCPU_TM=255 +define+ARM9M_RMK_MUT || exit 2
one tw_m rgn 40 && r=pass || r=fail; say ARM9M_RMK_MUT $r fail
for b in 8 16 32 64 128; do
  python3 $CL build tw_b work lsq $C -GCPU_TM=$((7 + b)) || exit 2
  all tw_b 20 1 && r=pass || r=fail; say "bit $b alone" $r pass
done
rm -rf $T/tw_b $T/tw_m; [ $bad = 0 ] && echo "ALL AS EXPECTED" || echo WRONG; exit $bad
