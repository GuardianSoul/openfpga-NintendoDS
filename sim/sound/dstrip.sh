#!/usr/bin/env bash
# The DS's sound rules of 2026-12-30 (sound.sv SHORT_DS R423, LAST_DS R424, HOLD_DS 2 R416): dstrip.sh REF [parts]
#   REF the tree before them. parts: off rules rows mut (all)
# off:   with the new parameters off the engine is proven equal to REF's (yosys, tm/off_eq.sh) with the card's settings (TM 63) and with every setting 0
# rules: each rule alone and all together against melonDS with the same rules (ds-rules-spu-dstrip.patch), the card's settings and the flops'
# rows:  the DS's own captures: 174 of ipcsnd "snd", 56 values of dsunits "sstop"; the engine before must fail both
# SETS="SND_LAST=1,SND_HOLD=2": only these of "rules"; FUZZ: random runs each
# mut:   a planted bug per rule, which the reference comparison and the rows must catch
set -uo pipefail
cd "$(dirname "$0")/../.."; export MELONDS=${MELONDS:-$HOME/Git/NDS_Pocket/references/melonDS}; ref=${1:?}; parts=${2:-off rules rows mut}; w=${WORK:-build/snd_dstrip}; mkdir -p $w; ok=1
C=tools/hwref/results/ds-20261230-dstrip; ROWS="--ds-rows $C/ipcsnd_snd.csv --ds-stop $C/dsunits_a7.csv"; F=${FUZZ:-60}
CARD="SND_DS_CAPTURE=1 SND_BUSYRAM=1 SND_PANW0=1 SND_TM=63"; ALL="SND_HOLD=2 SND_SHORT=1 SND_LAST=1"
say() { echo "$*"; case "$*" in *FAIL*) ok=0;; esac; }
bin() { make -s -n test-sound "$@" 2>/dev/null | tail -1 | awk '{print $1}'; }
build() { local b; b=$(bin "$@"); make -s "$b" VERILATOR="$PWD/tools/verilator-locked" "$@" > $w/build.log 2>&1 || { tail -5 $w/build.log; say "FAIL build $*"; return 1; }; B=$b; }
bug() { local t=$1 b=$2 n=$3; shift 3; nice $b "$@" > $w/$t.txt 2>&1; local r=$?     # TAG BINARY 0|1 ARGS: 0 must pass, 1 must fail
    grep -q "runs pass$" $w/$t.txt || r=99        # (stopped or crashed: no verdict)
    if { [ $n = 0 ] && [ $r = 0 ]; } || { [ $n = 1 ] && [ $r = 1 ]; }; then echo "ok   $t: $(tail -1 $w/$t.txt)"; else echo "FAIL $t (exit $r)"; grep -vE "^PASS" $w/$t.txt | head -14; fi; }
for p in $parts; do case $p in
off) git show $ref:rtl/sound/sound.sv > $w/ref.sv; git diff --quiet $ref -- rtl/sound/sound_ram.sv || say "FAIL sound_ram.sv changed"
    for t in 63 0; do bash sim/sound/tm/off_eq.sh $w/ref.sv rtl/sound/sound.sv $t $([ $t = 0 ] && echo 0 0 0 0) > $w/off$t.txt 2>&1 & done; wait
    for t in 63 0; do r=$(tail -1 $w/off$t.txt); case "$r" in *": EQUAL") say "ok   off, $r";; *) say "FAIL off, $r";; esac; done
    for q in SHORT_DS LAST_DS; do sed "s/parameter bit $q = 1'b0/parameter bit $q = 1'b1/" rtl/sound/sound.sv > $w/on.sv
        bash sim/sound/tm/off_eq.sh $w/ref.sv $w/on.sv 63 > $w/on$q.txt 2>&1 && say "FAIL $q on is proven equal: the proof sees nothing" || say "ok   $q on is not equal: $(grep "Of those" $w/on$q.txt)"; done;;
rules) i=0; IFS=, read -ra sets <<< "${SETS:-SND_HOLD=1,SND_SHORT=1,SND_LAST=1,SND_HOLD=2,$ALL}"
    for c in "${sets[@]}"; do
        build $CARD $c || continue; i=$((i+1)); bug "rules$i" $B 0 --synthetic --fuzz $F --seed $((i*100)) | sed "s/$/   ($c)/" | tee $w/o; grep -q ^FAIL $w/o && ok=0; done
    build SND_DS_CAPTURE=1 $ALL && { bug flops $B 0 --synthetic --fuzz $F --seed 900 | tee $w/o; grep -q ^FAIL $w/o && ok=0; };;
rows) build $CARD $ALL && { bug rows $B 0 $ROWS | tee $w/o; grep -E "ds-rows|ds-stop" $w/rows.txt; grep -q ^FAIL $w/o && ok=0; }
    build $CARD SND_HOLD=1 && { bug rows_before $B 1 $ROWS | tee $w/o; grep -E "ds-rows|ds-stop" $w/rows_before.txt; grep -q ^FAIL $w/o && ok=0; };;
mut) for m in SHORT LAST HOLD2; do build $CARD $ALL SND_MUT=SND_${m}_MUT || continue
        bug mut_${m}_model $B 1 --synthetic --fuzz 8 | tee $w/o; grep -q ^FAIL $w/o && ok=0
        bug mut_${m}_rows $B 1 $ROWS | tee $w/o; grep -E "ds-rows|ds-stop" $w/mut_${m}_rows.txt; grep -q ^FAIL $w/o && ok=0; done;;
esac; done
[ $ok = 1 ] && echo "SND_DSTRIP PASS ($parts)" || { echo "SND_DSTRIP FAIL ($parts)"; exit 1; }
