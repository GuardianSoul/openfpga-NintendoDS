#!/bin/bash
# ring_ahead.sh BUILD_DIR : nds_g3d_ring RA (one block asked for ahead) and FGI (a frame start in the idle clock cancels what begins there), at
# the card's settings and with NX2 and the late lines' copy (LLR): every line that is there on time reads back as its own frame's pixels, frames
# cut short included (+cut in a line's read, +cuta=1 at any clock). Planted bugs: RING_RA_MUT (the wrong block asked for), RING_RA_DROP_MUT (one of
# two blocks out swallowed), RING_FGI_MUT. "old" is the 0.6.0 ring (RA 0, FGI 0) under the same cuts: its wrong lines are the fault FGI repairs.
# CUT=1: only the cut frames. N: seeds a case for them (30)
cd "$(dirname "$0")/../.." || exit 2
B=$1; V=${VERILATOR:-tools/verilator-locked}; mkdir -p $B; fail=0; N=${N:-30}
b() { t=$1; shift; nice -n 10 $V --binary --timing -j 4 -O2 -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-MULTIDRIVEN -Wno-BLKANDNBLK --top-module tb_g3d_ring \
      -GYLAG=2 -GRPRI=1 -GWYLD=1 -GFENCE=1 -GCS=1 -GLEAD=192 -GRH_AT=2800 "$@" --Mdir $B/$t rtl/gpu3d/gpu3d_ram.sv rtl/ds/nds_g3d_ring.sv sim/ds/tb_g3d_ring.sv > $B/$t.log 2>&1 || { grep %Error $B/$t.log | head; exit 2; }; }
b old; b r0 -GFGI=1; b r1 -GRA=1 -GFGI=1; b r1q -GRA=1 -GFGI=1 -GNDQ=1; b r1nx -GRA=1 -GFGI=1 -GNX2=1; b r1ll -GRA=1 -GFGI=1 -GLLR=1
b mut -GRA=1 -GFGI=1 +define+RING_RA_MUT; b mutd -GRA=1 -GFGI=1 +define+RING_RA_DROP_MUT; b mutf -GRA=1 -GFGI=1 +define+RING_FGI_MUT
run() { nice -n 10 $B/$1/Vtb_g3d_ring +wack0=1 "${@:2}" 2>&1 | grep -E "^cut|^RA|^tb_g3d_ring|^beside|^PASS|^FAIL|ERROR|%Error" | tr '\n' ' '; }
[ -n "$CUT" ] || for a in "" "+busy=1 +wlag=60" "+busy=1 +wlag=60 +heavy=4 +slow=150 +skip=5"; do for d in r0 r1 r1q r1nx r1ll mut; do for s in 1 2 3; do
  o=$(run $d +seed=$s +frames=8 $a); echo "$d $a seed $s: $o"
  case "$d $o" in mut*PASS*) echo "  MUTANT MISSED"; fail=1 ;; mut*) ;; *PASS*) ;; *) fail=1 ;; esac
done; done; done
cuts() { local d=$1 a=$2 q o bad=0 c=0 l=0 w=0; for q in $(seq $N); do o=$(run $d +seed=$q +frames=40 +busy=1 +wlag=60 +slow=40 +cut=20 $a)
    case "$o" in *PASS*) case "$o" in *" clocks differ"*) case "$o" in *": 0 clocks differ"*) ;; *) bad=$((bad+1)) ;; esac ;; esac ;; *) bad=$((bad+1)) ;; esac
    c=$((c + $(echo "$o" | sed -n 's/.*cut: \([0-9]*\) frames.*/\1/p') + 0)); l=$((l + $(echo "$o" | sed -n 's/.*, \([0-9]*\) with two.*/\1/p') + 0)); w=$((w + $(echo "$o" | sed -n 's/.*way, \([0-9]*\) in the clock.*/\1/p') + 0)); done
  echo "cuts $d [$a]: $bad of $N runs wrong; $c frames cut, $l with two reads out, $w in the clock an operation begins"; echo $bad > $B/bad-$d-${a:+any}; }
for a in "" "+cuta=1"; do cuts old "$a" & cuts r0 "$a" & wait; cuts r1 "$a" & cuts r1q "$a" & wait; cuts r1nx "$a" & cuts r1ll "$a" & wait; cuts mutd "$a" & cuts mutf "$a" & wait; done
for d in r0 r1 r1q r1nx r1ll; do for a in "" any; do [ "$(cat $B/bad-$d-$a)" = 0 ] || { echo "  $d WRONG"; fail=1; }; done; done
for d in mutd mutf; do [ $(($(cat $B/bad-$d-) + $(cat $B/bad-$d-any))) -gt 0 ] || { echo "  $d MISSED"; fail=1; }; done
[ $fail = 0 ] && echo "ring_ahead: AS EXPECTED" || echo "ring_ahead: NOT AS EXPECTED"
exit $fail
