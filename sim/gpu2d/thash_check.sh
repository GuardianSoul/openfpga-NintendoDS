#!/bin/bash
# sim/gpu2d/thash_check.sh BUILD [REF]: gpu2d_bg THASH 5 (nds_top G2D_THASH) at the card's parameters (TEX_IDXW 8, EHASH 1),
# on tb_gpu2d, against REF's 2D engine: THASH 4 = every pixel and capture write in the same clock; THASH 5 = the same pictures
# (hash without clocks), the block reads of both printed. Scenes: the built-in ones and G2D_DUMPS. Three planted bugs in the
# index, each must change a picture (the write sweep, inv_v, is off on the card: AMF 0). PHASE=build|run|all.
cd "$(dirname "$0")/../.."; T=$PWD; B=${1:?BUILD}; REF=${2:-f7d1eae1e}; mkdir -p "$B"; B=$(realpath "$B"); fail=0
V=${VERILATOR:-/home/user/Git/NDS_Pocket/tools/verilator-locked}
MEL=${MELONDS:-/home/user/Git/NDS_Pocket/references/melonDS}
FILES="rtl/gpu2d/gpu2d_pkg.sv rtl/ds/nds_ram.sv rtl/gpu2d/gpu2d_ram.sv rtl/gpu2d/gpu2d_cache.sv rtl/gpu2d/gpu2d_bg.sv rtl/gpu2d/gpu2d_obj.sv rtl/gpu2d/gpu2d.sv"
CARD="-GPERSIST=1 -GOAM_CPU=1 -GWST_RF=1 -GOTEX_IDXW=8 -GOPFT=1 -GMOSAIC=1 -GCAPTURE=1 -GTAG_MLAB=1 -GCFL=1 -GAMF=0 -GCBD=1 -GER=0 -GCWF=0 -GWSPLIT=3 -GSZR=1 -GCBQ=1 -GPFN=1 -GOMQ=1 -GLBX=1"
VF="--cc --exe --build -j ${J:-6} -O3 --x-assign fast --x-initial fast -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL --top-module gpu2d $CARD"
OFF="-GTEX_IDXW=8 -GEHASH=1 -GTHASH=4"; ON="-GTEX_IDXW=8 -GEHASH=1 -GTHASH=5"
mk() {   # NAME TREE PARAMS
  local f="" x; for x in $FILES; do f="$f $2/$x"; done
  make -s -f sim/gpu2d/gpu2d.mk VERILATOR=$V MELONDS=$MEL G2D_BUILD=$B/$1 G2D_RTL="$f" G2D_VFLAGS="$VF $3" $B/$1/obj/Vgpu2d || { echo "build $1 failed"; exit 2; }
}
mut() {  # NAME 's/../../' : a copy of the cache with one planted bug
  local x; for x in $FILES; do mkdir -p $B/$1.src/$(dirname $x); cp $x $B/$1.src/$x; done
  sed -i -e "$2" $B/$1.src/rtl/gpu2d/gpu2d_cache.sv
  cmp -s rtl/gpu2d/gpu2d_cache.sv $B/$1.src/rtl/gpu2d/gpu2d_cache.sv && { echo "planted bug $1 changed nothing"; exit 2; }
  mk $1 $B/$1.src "$ON"
}
MUTS="idx_b7 idx_b3 idx_tag"
if [ "${PHASE:-all}" != run ]; then
  for x in $FILES; do mkdir -p $B/ref.src/$(dirname $x); git show $REF:$x > $B/ref.src/$x; done
  mk ref $B/ref.src "$OFF"; mk off $T "$OFF"; mk on $T "$ON"
  mut idx_b7  "s/IDXW'({b\[14\] ^ b\[7\]/IDXW'({b[14]/"      # b[7] in neither index nor tag: blocks 128 apart are one
  mut idx_b3  "s/b\[11\] ^ b\[3\]/b[11]/"                     # b[3] likewise: tiles 8 blocks apart
  mut idx_tag "s/return TW'(b\[VLO-1:IDXW\]);/return TW'(b[VLO-1:IDXW]) \& ~(HASH == 5 ? TW'(64) : TW'(0));/"   # the tag without b[14]: the two engines' blocks are one
fi
[ "${PHASE:-all}" = build ] && exit 0
RUNS="--scenes|--scenes --jitter 20"; for d in ${G2D_DUMPS-$(ls /home/user/Git/NDS_Pocket/build/census/gpu2d/*.g2d)}; do RUNS="$RUNS|--dump $d"; done
pic() { sed -E 's/^(PASS|FAIL) +([^ ]+) .* diff +([0-9]+) .* pix ([0-9a-f]+).*/\2 \3 \4/'; }
export B; k=0; list=""; IFS='|'; for a in $RUNS; do k=$((k + 1)); for n in ref off on; do list="$list$n $k $a
"; done; done; IFS=' '; for m in $MUTS; do list="$list$m 0 --scenes
"; done     # every run first, JOBS (8) at a time
printf '%s' "$list" | xargs -P ${JOBS:-8} -L 1 sh -c 'n=$0; k=$1; shift; $B/$n/obj/Vgpu2d "$@" > $B/$n.$k.out 2>&1; echo "exit $?" >> $B/$n.$k.out'
k=0; IFS='|'; for a in $RUNS; do IFS=' '; k=$((k + 1))
  for n in ref off on; do cp $B/$n.$k.out $B/$n.out; grep -E "^(PASS|FAIL) +[^ ]+ +lines" $B/$n.out > $B/$n.res; done
  [ -s $B/ref.res ] || { echo "WRONG $a: no result: $(tail -2 $B/ref.out)"; fail=1; }
  cmp -s $B/ref.res $B/off.res && echo "same  off $a: $(wc -l < $B/off.res) runs, clock for clock" || { echo "DIFF  off $a"; fail=1; }
  if cmp -s <(pic < $B/ref.res) <(pic < $B/on.res); then echo "same  on  $a: $(wc -l < $B/on.res) runs, the same pictures, $(grep -c ^PASS $B/on.res) as the golden renderer; blocks $(sed -E 's/.*fills +([0-9]+).*/\1/' $B/ref.res | awk '{n += $1} END {print n}') -> $(sed -E 's/.*fills +([0-9]+).*/\1/' $B/on.res | awk '{n += $1} END {print n}')"
  else echo "DIFF  on  $a: $(diff <(pic < $B/ref.res) <(pic < $B/on.res) | grep '^>' | head -3 | tr '\n' ' ')$(grep -m1 -i "error\|fatal" $B/on.out)"; fail=1; fi
IFS='|'; done; IFS=' '
res() { grep -E "^(PASS|FAIL) +[^ ]+ +lines" "$1" | pic; }; res $B/on.1.out > $B/on.pic
for m in $MUTS; do
  res $B/$m.0.out | diff $B/on.pic - | grep "^>" > $B/$m.dif
  [ -s $B/$m.dif ] && echo "ok    planted $m caught: $(wc -l < $B/$m.dif) runs differ ($(awk '{print $2}' $B/$m.dif | head -4 | tr '\n' ' '))" || { echo "WRONG planted $m not caught"; fail=1; }
done
# a turned bitmap's rows stay in the cache on either engine: at most a tenth of the block reads for the two shapes THASH 4
# lost (rot90-0: 128 wide, 256 colors; rot90-5: 512 wide, 32K colors, on engine A: B's 128 KiB repeat), no more for the others
for n in ref on; do grep " rot90-" $B/$n.1.out | sed -E 's/^[A-Z]+ +([^ ]+) .*fills +([0-9]+).*/\1 \2/' > $B/$n.rot; done
rot=$(paste -d' ' $B/ref.rot $B/on.rot | awk '{t = $1 ~ /^rot90-(0|5-0)/; bad = t ? $4 * 10 > $2 : $4 > $2; print (bad ? "WRONG " : "ok    ") $1 ": blocks " $2 " -> " $4} END {if (NR != 12) print "WRONG " NR " turned scenes"}'); echo "$rot"
grep -q WRONG <<< "$rot" && fail=1
[ $fail = 0 ] && echo "thash_check: AS EXPECTED" || echo "thash_check: NOT AS EXPECTED"; exit $fail
