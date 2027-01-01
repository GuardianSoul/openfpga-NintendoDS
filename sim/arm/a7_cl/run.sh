#!/bin/bash
# The ARM7's code in main RAM, A7_CL 0 and 1 (tb.sv): build, the timing kernels, random programs beside the ARM9 and sound, planted bugs
#   run.sh build | time | rand [SEEDS] | self | ref [GIT_REF] | mut   (build first; ref and mut need the programs of rand and self)
S=$(realpath "$0"); cd "$(dirname "$0")/../../.." || exit 1
O=build/a7cl; mkdir -p $O; T=sim/arm/a7_cl
F="rtl/gpu2d/gpu2d_pkg.sv rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv rtl/ds/nds_vram.sv rtl/arm/arm_pkg.sv rtl/ds/nds_spi.sv rtl/sound/sound_ram.sv rtl/sound/sound.sv rtl/arm/arm_thumb.sv rtl/arm/arm_mul.sv rtl/arm/arm7_ds.sv rtl/ds/nds_arm7_port.sv rtl/ds/nds_fabric.sv rtl/ds/nds_mr_arb.sv rtl/ds/nds_lcache.sv rtl/ds/nds_ram.sv
   rtl/gpu2d/gpu2d_ram.sv rtl/gpu3d/gpu3d_ram.sv rtl/pocket/nds_psram.sv sim/phase1/cram_model.sv sim/phase1/sim_prims.sv $T/tb.sv"
build() { # NAME CL [defines]
    local n=$1 cl=$2; shift 2
    nice -n 15 tools/verilator-locked --binary --timing --assert --threads 1 -j 4 -O2 -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD --top-module tb_a7cl ${cl:+-GCL=$cl} "$@" --Mdir $O/$n $F > $O/$n.log 2>&1 || { grep -m5 "%Error" $O/$n.log; return 1; }; }
sim() { nice -n 15 $O/$1/Vtb_a7cl +img=$O/$2.main.hex +wram=$O/$2.wram.hex "${@:3}"; }
case $1 in
tp) # BUILDS: the rows beside an ARM9 that polls a timer, as in arm7time
    python3 $T/gen.py $O time || exit 1; shift; for c in "$@"; do sim $c time +pollio > $O/time.$c.txt; grep -a "WRONG [1-9]\|WRONG at\|rror\|TIMEOUT" $O/time.$c.txt | head -4; done; python3 $T/rows.py $O "$@";;
t1) python3 $T/gen.py $O time || exit 1; shift; for c in "$@"; do sim $c time > $O/time.$c.txt; grep -a "WRONG [1-9]\|WRONG at\|rror\|TIMEOUT" $O/time.$c.txt | head -4; done; python3 $T/rows.py $O "$@";;
r295) # BUILDS: the DS's 18 fetch rows (R295), by the DS probe's own loops
    python3 $T/gen.py $O r295 || exit 1; shift; for c in "$@"; do sim $c r295 ${PL:-} > $O/r295.$c.txt; grep -a "WRONG [1-9]\|WRONG at\|rror:\|TIMEOUT" $O/r295.$c.txt | head -4; done; python3 $T/rows295.py $O "$@";;
eqoff) # GIT_REF: the core and the port of GIT_REF at A7_CL 63 against these: the same clocks (c63 built before; programs of r295, time, rand and data there)
    mkdir -p $O/eq; for f in arm/arm7_ds ds/nds_arm7_port; do git show ${2:?GIT_REF}:rtl/$f.sv > $O/eq/${f#*/}.sv || exit 1; done
    F=$(echo $F | sed "s#rtl/arm/arm7_ds.sv#$O/eq/arm7_ds.sv#; s#rtl/ds/nds_arm7_port.sv#$O/eq/nds_arm7_port.sv#"); build c63ref 63 || exit 1; ok=0; bad=0
    for p in r295 time rand1 rand1v rand2 rand2v rand3 rand3v data1 data2 data3 data4; do for n in "+noise=0" "+noise=40" "+noise=120 +vcnt=6"; do
        a=$(sim c63ref $p $n | grep -a 'MARK\|END\|WRONG\|WAKE'); b=$(sim c63 $p $n | grep -a 'MARK\|END\|WRONG\|WAKE'); [ -n "$a" ] && [ "$a" = "$b" ] && ok=$((ok+1)) || { bad=$((bad+1)); echo "$p $n differs"; }; done; done
    echo "$2 against these files, A7_CL 63: $ok runs the same clock for clock, $bad not";;
refb) F=$(echo $F | sed "s#rtl/ds/\(nds_arm7_port\|nds_fabric\).sv#$O/ref_\1.sv#g"); build ref 0 +define+REF && echo built;;
one) build $2 $3 ${@:4} && echo built $2;;
build) build cl0 0 && build cl1 1 && echo built;;
time) python3 $T/gen.py $O time || exit 1
    for p in "" +poll; do for c in cl0 cl3; do sim $c time $p > $O/time.$c.txt; grep -a "WRONG [1-9]\|WRONG at\|rror" $O/time.$c.txt | grep -v "WRONG 0" | head -5; done; echo "${p:-the ARM7 alone}"; python3 $T/rows.py $O cl0 cl1; done;;
rand) # BUILDS: SEEDS="1 2 3" run.sh rand cl0 cl3
    for s in ${SEEDS:-1 2 3}; do for v in "" vram; do python3 $T/gen.py $O rand $s $v || exit 1; for c in "${@:2}"; do for n in "+noise=0" "+noise=40" "+noise=120" "+noise=60 +vcnt=6"; do
        echo "$c seed $s ${v:-main} $n: $(sim $c rand$s${v:0:1} $n +seed=$s | grep -a "END\|WRONG\|rror" | tail -3 | cut -c1-330)"; done; done; done; done;;
ref) # the port and the fabric of GIT_REF: A7_CL 0 must take the same clocks (the programs of rand, data and self must be there)
    for f in nds_arm7_port nds_fabric; do git show ${2:?GIT_REF}:rtl/ds/$f.sv > $O/ref_$f.sv || exit 1; done; bash $S refb || exit 1
    python3 $T/gen.py $O time; ok=0; bad=0
    for p in time rand1 rand1v rand2 rand2v data1 data2 self selfv; do for n in "+noise=0" "+noise=40" "+noise=120 +vcnt=6"; do
        [ -f $O/$p.main.hex ] || { echo "no $p"; exit 1; }
        a=$(sim ref $p $n | grep -a 'MARK\|END\|WRONG'); b=$(sim cl0 $p $n | grep -a 'MARK\|END\|WRONG'); [ -n "$a" ] && [ "$a" = "$b" ] && ok=$((ok+1)) || { bad=$((bad+1)); echo "$p $n differs"; }; done; done
    echo "$2 against A7_CL 0: $ok runs the same clock for clock, $bad not";;
self) for v in "" vram; do python3 $T/gen.py $O self 0 $v || exit 1; for c in cl0 cl1 ${2:-}; do for n in 0 40; do
        echo "$c self ${v:-main} noise $n: $(sim $c self${v:0:1} +noise=$n | grep -a "END\|WRONG" | tail -1)"; done; done; done;;
data) for s in ${SEEDS:-1 2 3 4}; do python3 $T/gen.py $O data $s || exit 1; for c in ${@:2}; do for n in "+noise=0" "+noise=40" "+noise=120" "+noise=200"; do
        echo "$c data seed $s $n: $(sim $c data$s $n +seed=$s | grep -a "END\|WRONG\|rror" | tail -3 | cut -c1-330)"; done; done; done;;
far) # BUILDS (one n15 127 -GNM=15): where the DS has nothing (R125); the run ends by +max, in the mirror's fetches. Planted bugs: A7P_NMI_MUT A7P_NML_MUT FAB_NMC_MUT FAB_NM9_MUT FAB_EM7_MUT
    for c in ${@:2}; do for s in ${SEEDS:-1 2 3}; do python3 $T/gen.py $O far $s || exit 1; for n in "+noise=0" "+noise=60" "+noise=120 +snw=3" "+wild=4" "+wild=1"; do
        echo "$c far seed $s $n: $(sim $c far$s $n +seed=$s +max=${MAX:-900000} 2>&1 | grep -a "NOTHING\|END\|WRONG [a-z]\|rror:" | sed 's/^END.*\(HASH\)/\1/' | tail -4 | cut -c1-200 | tr '\n' ' ')"; done; done; done;;
eqnm) # GIT_REF: the port and the fabric of GIT_REF (before NM) at A7_CL 63 against these with NM 0: the same clocks (n0 built before; the programs are made here)
    mkdir -p $O/eq; for f in nds_arm7_port nds_fabric; do git show ${2:?GIT_REF}:rtl/ds/$f.sv > $O/eq/$f.sv || exit 1; done
    F=$(echo $F | sed "s#rtl/ds/\(nds_arm7_port\|nds_fabric\).sv#$O/eq/\1.sv#g"); [ -n "${SKIPB:-}" ] || build n0ref 63 +define+NO_NM || exit 1; ok=0; bad=0
    python3 $T/gen.py $O time; for s in 1 2 3; do python3 $T/gen.py $O rand $s; python3 $T/gen.py $O rand $s vram; python3 $T/gen.py $O data $s; python3 $T/gen.py $O far $s; done
    for p in time rand1 rand1v rand2 rand2v rand3 rand3v data1 data2 data3 far1 far2 far3; do for n in "+noise=0" "+noise=40" "+noise=120 +vcnt=6" "+wild=2"; do
        a=$(sim n0ref $p $n +max=900000 | grep -a 'MARK\|END\|WRONG\|WAKE\|HING'); b=$(sim n0 $p $n +max=900000 | grep -a 'MARK\|END\|WRONG\|WAKE\|HING'); [ -n "$a" ] && [ "$a" = "$b" ] && ok=$((ok+1)) || { bad=$((bad+1)); echo "$p $n differs"; }; done; done
    echo "$2 against these files with NM 0: $ok runs the same clock for clock, $bad not";;
coll) # BUILDS: a sound write that ends in the clock of a VRAM or VRAMCNT write (nds_fabric mon_two); planted bug: one mut 3 +define+A7P_TWO_MUT;
      # a source before mon_two: one old 3 +define+NO_TWO
    for s in ${SEEDS:-1 2 3 4}; do python3 $T/gen.py $O data $s || exit 1; for c in ${@:2}; do for n in 1 2 3; do
        echo "$c data seed $s $n: $(sim $c data$s +noise=120 +snw=2 +snv +vcnt=6 +seed=$n | grep -a "END\|WRONG\|rror" | tail -3 | cut -c1-330)"; done; done; done;;
mut) # planted faults of A7_CL 3: each must give a wrong word or a row off the DS (CLP: the pace's), on programs of rand and self
    for m in ${@:2}; do build $m 3 +define+$m || exit 1; done;;
mrun) for m in ${@:2}; do n=0; for p in rand1 rand1v data1; do for x in "+noise=0" "+noise=60 +vcnt=6" "+noise=120"; do sim $m $p $x +seed=1 +max=3000000 | grep -a END | grep -q "WRONG 0  *$" || n=$((n+1)); done; done; echo "$m: $n of 9 runs wrong"; done;;
esac
