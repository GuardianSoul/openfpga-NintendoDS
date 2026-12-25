#!/bin/bash
# tc_eq/run.sh build | run [N]: the geometry engine with LFP, C0R, HC0R, VPE, LTM, CWN, CWR, PWS and APA (core_top_ds GX_*) in lockstep with the engine of BASE at the
# card's parameters: every output of the engine and both read words of its register file at every clock. N: a planted bug, the line in gxsteps.t075.muts
cd "$(dirname "$0")/../../.." || exit 1; W=$PWD; BASE=${BASE:-b5b00cb38}; T=build/gxsteps/tb_mdsas1tct5t6t7t8
if [ "$1" = build ]; then
    mkdir -p build/tc_eq; git show $BASE:rtl/gpu3d/gpu3d_gxeng.sv | sed 's/^module gpu3d_gxeng #/module gpu3d_gxeng_r0 #/' > build/tc_eq/gpu3d_gxeng_r0.sv
    MUTS=$W/sim/gpu3d/gxsteps.t075.muts EXTRA="-DGX_A123_EQ -I$W/sim/gpu3d/tc_eq $W/build/tc_eq/gpu3d_gxeng_r0.sv" bash sim/gpu3d/gxsteps.sh mut dsas1tct5t6t7t8; exit; fi
r=0; one() { n=$1; shift; o=$(nice -n 10 timeout 1500 $T "$@" +verilator+error+limit+100000 ${M:++mut=$M} 2>&1); c=$(grep '^ENGEQ clocks' <<<"$o" | tail -1); e=$(grep -c 'FWT:\|gxrf:\|LFP:\|C0R:\|HC0R:\|CWN:\|CWR:\|PWS:' <<<"$o")
    ok=PASS; grep -q ': 0 differing.*register file 0$' <<<"$c" && [ "$e" = 0 ] || { ok=FAIL; r=1; }; echo "$ok $n | $c | $e errors"; }
M=$2; D=build/data
for f in ${LISTS:-$D/streams/dir_*.gx.bin $D/streams/cmd_vtx*.gx.bin $D/streams/cmd_*test.gx.bin $D/streams/cmd_normal*.gx.bin}; do one "$(basename $f .gx.bin)" --trace $f --frames 3; [ "$(basename $f)" = dir_cut.gx.bin ] || one "$(basename $f .gx.bin) packed" --packed --trace $f --frames 3; done
[ -n "$LISTS" ] || for t in replay/mkds replay/hg-ow replay/hg-battle burnout/gx-race kh-plaza gsdd-battle; do f=$D/traces/$t/gx.bin; [ -f $f ] && one "$t" --trace $f --frames 3; done
[ -n "$LISTS" ] || for s in 1 2 3; do one "synth $s" --synth 12 --seed $s; one "wild $s" --synth 12 --seed $s --wild; done
exit $r
