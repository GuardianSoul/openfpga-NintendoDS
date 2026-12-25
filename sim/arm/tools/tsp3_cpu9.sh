#!/usr/bin/env bash
# CPU_TM 256 and up (docs/results/tsp3-cpu-20261223) against the source before them with CPU_TM 255, the card's settings: random programs and
# region borders with a fixed latency and with random waits, every test program clock by clock, each planted bug.
#   tsp3_cpu9.sh BITS MUTANT...    REF=commit    SRC=commit (else the working tree)    PART=main | mut | bits (each bit alone beside BASE)    TAG=name of the builds    BASE=CPU_TM of the reference (255)
set -uo pipefail
cd "$(dirname "$0")/../../.."; N=${TAG:-t3}; B=${BASE:-255}; ref=${REF:-7cd92426b}; bits=$1; shift; CL=sim/arm/tools/cyc_lockstep.py; T=build/cyc_lockstep; C="-GA9_CUT=15 -GA7_MULH=1"; bad=0
P=("+blat=0 +brnd=9 +bgap=35 +npre=30" "+blat=2 +brnd=25 +bgap=10 +npre=50 +bfab=1" "+blat=1 +bgap=60")
one() { local o r=0; o=$(GEN=$2 bash sim/arm/tools/ldwb_test.sh $T/t3_ref/obj/Vtb_arm $T/$1/obj/Vtb_arm $3 ${4:-}) || r=1; tail -4 <<< "$o" | cut -c1-200
  awk '/clocks/ {exit $(NF-2) != $NF}' <<< "$o" || { echo "$2: other clocks"; r=1; }; return $r; }
all() { local g p r=0; for p in "" "${P[@]:0:$3}"; do echo "  ${p:-fixed latency}"; for g in rgn ldwb lmul req1 call tbl mode exc blk; do one $1 $g $2 "$p" || r=1; done; done; return $r; }
say() { [ "$2" = "$3" ] && echo "ok $1: $2" || { echo "WRONG $1: $2 (wanted $3)"; bad=1; }; }
[ -x $T/t3_ref/obj/Vtb_arm ] || OVR=tb_arm OVR_DIR=$PWD/sim/arm python3 $CL build t3_ref $ref lsq $C -GCPU_TM=$B || exit 2
if [ "${PART:-main}" = main ]; then
  python3 $CL build ${N}_on ${SRC:-work} lsq $C -GCPU_TM=$((B + bits)) || exit 2
  one ${N}_on rgn 200 && all ${N}_on 40 3 && r=pass || r=fail; say random $r pass
  python3 $CL run t3_ref | tail -2; python3 $CL run ${N}_on | tail -2; echo "traces: $(ls $T/${N}_on/t | wc -l)"
  o=$(python3 $CL diff t3_ref ${N}_on) && ! grep -q "^0 files" <<< "$o" && r=pass || r=fail; tail -5 <<< "$o"; say programs $r pass
fi
[ "${PART:-mut}" = mut ] && for m in "$@"; do
  python3 $CL build ${N}_$m ${SRC:-work} lsq $C -GCPU_TM=$((B + bits)) +define+$m || exit 2
  all ${N}_$m 20 1 > $T/${N}_$m.log 2>&1 && r=pass || r=fail; grep -m2 "Error\|ERROR" $T/${N}_$m.log | cut -c1-200; grep equal $T/${N}_$m.log; say $m $r fail; rm -rf ${T:?}/${N}_$m
done
[ "${PART:-bits}" = bits ] && for ((b = 256; b <= bits; b *= 2)); do (( bits & b )) || continue
  python3 $CL build ${N}_b$b ${SRC:-work} lsq $C -GCPU_TM=$((B + b)) || exit 2
  all ${N}_b$b 20 1 && r=pass || r=fail; say "bit $b alone" $r pass; rm -rf ${T:?}/${N}_b$b
done
[ $bad = 0 ] && echo "ALL AS EXPECTED" || echo WRONG; exit $bad
