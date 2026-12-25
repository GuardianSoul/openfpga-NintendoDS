#!/usr/bin/env bash
# sound.sv TM: run.sh [REF] [cycles] [seeds]. REF (the engine before TM) against this tree with TM 0 and TM 31, then one planted
# bug for each bit, which must differ (seeds 1 up to 4 until one does)
# 2026-12-23, TM 31: 8 seeds x 12,000,000 clocks, 0 differ; SND_TM8_MUT and SND_TM16_MUT caught at seed 1. Off: off_eq.sh, equal at 7 and 0
set -uo pipefail
cd "$(dirname "$0")/../../.."; ref=${1:-739992825}; cyc=${2:-12000000}; seeds=${3:-8}; w=${WORK:-build/snd_tm}; rm -rf $w; mkdir -p $w; ok=1
for f in sound_ram sound; do git show $ref:rtl/sound/$f.sv | sed -E 's/\b(sound_(ram|fifo_ram|mlab|cpu_ram|run_ram|capbuf|adpcm_step|ram_init))\b/old_\1/g; s/^module sound\b/module old_sound/' > $w/old_$f.sv; done
build() { tools/verilator-locked --binary --timing -j ${JOBS:-4} -Wno-fatal -Wno-lint -Wno-style ${2:+"+define+$2"} --top-module tb_snd_tm --Mdir $w/$1 rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv \
    $w/old_sound_ram.sv $w/old_sound.sv rtl/sound/sound_ram.sv rtl/sound/sound.sv sim/sound/tm/tb_snd_tm.sv > $w/$1.log 2>&1 || { grep -m5 %Error $w/$1.log; echo "$1: build failed"; ok=0; return 1; }; }
if build clean; then
    for s in $(seq $seeds); do [ $((s % 4)) = 1 ] && wait; nice -n 10 $w/clean/Vtb_snd_tm +seed=$s +calm=$((s % 2)) +slow=$((s % 4 / 2)) +cycles=$cyc > $w/s$s.log 2>&1 & done; wait
    for s in $(seq $seeds); do tail -n 40 $w/s$s.log | grep -E "EQUIV|DIFF|TOO LITTLE|^clock|end tests|loop-back|ERROR" | head -8; grep -q "EQUIVALENT:" $w/s$s.log && ! grep -q "ERROR" $w/s$s.log || ok=0; done
fi
for m in ${MUTS:-SND_TM1_MUT SND_TM2_MUT SND_TM4_MUT SND_TM8_MUT SND_TM16_MUT}; do
    build $m $m || continue; r=MISSED
    for s in 1 2 3 4; do nice -n 10 $w/$m/Vtb_snd_tm +seed=$s +calm=$((s % 2)) +slow=$((s % 4 / 2)) +cycles=$cyc > $w/$m.txt 2>&1; grep -q "clock .*differ" $w/$m.txt && { r="caught, seed $s: $(grep -m1 'clock .*differ' $w/$m.txt)"; break; }; done
    [ "$r" = MISSED ] && ok=0; echo "$m: $r"; rm -rf $w/$m
done
[ $ok = 1 ] && echo "SND_TM PASS" || { echo "SND_TM FAIL"; exit 1; }
