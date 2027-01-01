#!/usr/bin/env bash
# sound.sv RUN1 (the run state in one M10K, docs/results/room-sound-20261231) with the Pocket build's settings: run.sh REF [cycles] [seeds] [parts]
#   REF the engine before RUN1. parts: off on mut (all)
# off: with RUN1 off the engine is proven equal to REF's at TM 63 and 0 (yosys, tm/off_eq.sh), and one with RUN1 on is not
# on:  REF, this tree and this tree with RUN1 side by side, every output on every clock (tb_snd_run1.sv): SEEDS with ce 1, as tm/run.sh, and as many with ce at random or every second clock;
#      resets within the store's last rows, and accesses of the ARM7 waiting and served there, must have come
# mut: each planted bug must be found: by the check in sound.sv, and (SND_RUN1_NOCHECK) by the outputs alone
set -uo pipefail
cd "$(dirname "$0")/../../.."; ref=${1:?}; cyc=${2:-12000000}; seeds=${3:-8}; parts=${4:-off on mut}; w=${WORK:-build/snd_run1}; mkdir -p $w; ok=1; J=${PAR:-3}; X="-GCAPTURE=1 -GSHORT_DS=1 -GLAST_DS=1 -GNM=1"
[ -f "${OLD:-}" ] && cp "$OLD" $w/ref.sv || git show $ref:rtl/sound/sound.sv > $w/ref.sv; [ -f "${OLDRAM:-}" ] && cp "$OLDRAM" $w/refram.sv || git show $ref:rtl/sound/sound_ram.sv > $w/refram.sv
sed -E 's/\b(sound_(ram|fifo_ram|mlab|cpu_ram|run_ram|capbuf|adpcm_step|ram_init))\b/old_\1/g; s/^module sound\b/module old_sound/' $w/ref.sv > $w/old_sound.sv
sed -E 's/\b(sound_(ram|fifo_ram|mlab|cpu_ram|run_ram|capbuf|adpcm_step|ram_init))\b/old_\1/g' $w/refram.sv > $w/old_sound_ram.sv
build() { local n=$1; shift; tools/verilator-locked --binary --timing -j ${JOBS:-6} -O3 -Wno-fatal -Wno-lint -Wno-style $(for d in "$@"; do printf ' +define+%s' $d; done) --top-module tb_snd_run1 --Mdir $w/$n rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv \
    $w/old_sound_ram.sv $w/old_sound.sv rtl/sound/sound_ram.sv rtl/sound/sound.sv sim/sound/run1/tb_snd_run1.sv > $w/$n.log 2>&1 || { grep -m5 %Error $w/$n.log; echo "$n: build failed"; ok=0; return 1; }; }
one() { nice $w/$1/Vtb_snd_run1 +seed=$2 +calm=$(($2 % 2)) +slow=$(($2 % 4 / 2)) +ce=$3 +cycles=$4 > $w/$1.$2.$3.txt 2>&1; }
for p in $parts; do case $p in
off) for t in 63 0; do XG=$([ $t = 0 ] || echo "$X") bash sim/sound/tm/off_eq.sh $w/ref.sv rtl/sound/sound.sv $t $([ $t = 0 ] && echo 0 0 0 0 || echo 2 1 1 1) > $w/off$t.txt 2>&1; r=$(tail -1 $w/off$t.txt); echo "off, $r"; case "$r" in *": EQUAL") ;; *) ok=0;; esac; done
    sed "s/parameter bit RUN1 = 1'b0/parameter bit RUN1 = 1'b1/" rtl/sound/sound.sv > $w/on.sv
    XG=$X bash sim/sound/tm/off_eq.sh $w/ref.sv $w/on.sv 63 2 1 1 1 > $w/offon.txt 2>&1 && { echo "RUN1 on is proven equal: the proof sees nothing"; ok=0; } || echo "RUN1 on is not proven equal, as it must be";;
on) if build clean; then
        k=0; for s in $(seq $seeds); do for c in 0 $((1 + s % 2)); do k=$((k + 1)); [ $k -gt $J ] && wait -n; one clean $s $c $cyc & done; done; wait
        for s in $(seq $seeds); do for c in 0 $((1 + s % 2)); do f=$w/clean.$s.$c.txt; echo "seed $s ce $c: $(grep -hoE '^ *(EQUIV|DIFF|TOO LITTLE).*|^clock.*|.*(ERROR|Error).*' $f | sed 's/^ *//' | head -3)"; grep -E "behind a store" $f; grep -qE "^ *EQUIVALENT:" $f && ! grep -qi "error" $f || ok=0; done; done
        for f in "waits in [1-9][0-9]* and [1-9]" "served in [1-9]" "the next load in [1-9]" "resets there [1-9][0-9]* and [1-9]"; do cat $w/clean.*.txt | grep -qE "$f" || { echo "never asked: $f"; ok=0; }; done
    fi;;
mut) for m in ${MUTS:-SND_RUN1_SH_MUT SND_RUN1_LSV_MUT SND_RUN1_ENT_MUT SND_RUN1_REG_MUT SND_RUN1_ROW_MUT SND_RUN1_NOST_MUT}; do for q in "" SND_RUN1_NOCHECK; do
        build $m$q $m $q || continue; r=MISSED
        for s in 1 2 3 4; do one $m$q $s 0 $cyc; g=$(grep -hoE -m1 'sound RUN1: .*|clock [0-9]*: differ' $w/$m$q.$s.0.txt | cut -c1-90); [ -n "$g" ] && { r="caught, seed $s: $g"; break; }; done
        [ "$r" = MISSED ] && ok=0; echo "$m${q:+ by the outputs}: $r"; rm -rf $w/$m$q; done; done;;
esac; done
[ $ok = 1 ] && echo "SND_RUN1 PASS ($parts)" || { echo "SND_RUN1 FAIL ($parts)"; exit 1; }
