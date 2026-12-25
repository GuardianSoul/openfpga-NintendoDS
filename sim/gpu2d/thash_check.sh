#!/bin/bash
# sim/gpu2d/thash_check.sh BUILD [REF]: gpu2d_bg THASH 4 (nds_top G2D_THASH) at the card's parameters (TEX_IDXW 8, EHASH 1),
# on tb_gpu2d, against REF's 2D engine: THASH 0 = every pixel and capture write in the same clock; THASH 4 = the same pictures
# (hash without clocks), the block reads of both printed. Scenes: the built-in ones and G2D_DUMPS. Three planted bugs in the
# index, each must change a picture (the write sweep, inv_v, is off on the card: AMF 0). PHASE=build|run|all.
cd "$(dirname "$0")/../.."; T=$PWD; B=${1:?BUILD}; REF=${2:-c2b3694a7}; mkdir -p "$B"; B=$(realpath "$B"); fail=0
V=${VERILATOR:-/home/user/Git/NDS_Pocket/tools/verilator-locked}
MEL=${MELONDS:-/home/user/Git/NDS_Pocket/references/melonDS}
FILES="rtl/gpu2d/gpu2d_pkg.sv rtl/ds/nds_ram.sv rtl/gpu2d/gpu2d_ram.sv rtl/gpu2d/gpu2d_cache.sv rtl/gpu2d/gpu2d_bg.sv rtl/gpu2d/gpu2d_obj.sv rtl/gpu2d/gpu2d.sv"
CARD="-GPERSIST=1 -GOAM_CPU=1 -GWST_RF=1 -GOTEX_IDXW=8 -GOPFT=1 -GMOSAIC=1 -GCAPTURE=1 -GTAG_MLAB=1 -GCFL=1 -GAMF=0 -GCBD=1 -GER=0 -GCWF=0 -GWSPLIT=3 -GSZR=1 -GCBQ=1 -GPFN=1 -GOMQ=1 -GLBX=1"
VF="--cc --exe --build -j ${J:-6} -O3 --x-assign fast --x-initial fast -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL --top-module gpu2d $CARD"
OFF="-GTEX_IDXW=8 -GEHASH=1 -GTHASH=0"; ON="-GTEX_IDXW=8 -GEHASH=1 -GTHASH=4"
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
  mut idx_tag "s/return TW'(b\[VLO-1:IDXW\]);/return TW'(b[VLO-1:IDXW]) \& ~(HASH == 4 ? TW'(64) : TW'(0));/"   # the tag without b[14]: the two engines' blocks are one
fi
[ "${PHASE:-all}" = build ] && exit 0
RUNS="--scenes|--scenes --jitter 20"; for d in ${G2D_DUMPS-$(ls /home/user/Git/NDS_Pocket/build/census/gpu2d/*.g2d)}; do RUNS="$RUNS|--dump $d"; done
pic() { sed -E 's/^(PASS|FAIL) +([^ ]+) .* diff +([0-9]+) .* pix ([0-9a-f]+).*/\2 \3 \4/'; }
IFS='|'; for a in $RUNS; do IFS=' '
  for n in ref off on; do $B/$n/obj/Vgpu2d $a > $B/$n.out 2>&1; echo "exit $?" >> $B/$n.out; grep -E "^(PASS|FAIL) +[^ ]+ +lines" $B/$n.out > $B/$n.res; done
  [ -s $B/ref.res ] || { echo "WRONG $a: no result: $(tail -2 $B/ref.out)"; fail=1; }
  cmp -s $B/ref.res $B/off.res && echo "same  off $a: $(wc -l < $B/off.res) runs, clock for clock" || { echo "DIFF  off $a"; fail=1; }
  if cmp -s <(pic < $B/ref.res) <(pic < $B/on.res); then echo "same  on  $a: $(wc -l < $B/on.res) runs, the same pictures, $(grep -c ^PASS $B/on.res) as the golden renderer; blocks $(sed -E 's/.*fills +([0-9]+).*/\1/' $B/ref.res | awk '{n += $1} END {print n}') -> $(sed -E 's/.*fills +([0-9]+).*/\1/' $B/on.res | awk '{n += $1} END {print n}')"
  else echo "DIFF  on  $a: $(diff <(pic < $B/ref.res) <(pic < $B/on.res) | grep '^>' | head -3 | tr '\n' ' ')$(grep -m1 -i "error\|fatal" $B/on.out)"; fail=1; fi
IFS='|'; done; IFS=' '
$B/on/obj/Vgpu2d --scenes 2> /dev/null | pic > $B/on.pic
for m in $MUTS; do
  $B/$m/obj/Vgpu2d --scenes 2> /dev/null | pic | diff $B/on.pic - | grep '^>' | grep -v "^> \(PASS\|FAIL\):" > $B/$m.dif
  [ -s $B/$m.dif ] && echo "ok    planted $m caught: $(wc -l < $B/$m.dif) runs differ ($(awk '{print $2}' $B/$m.dif | head -4 | tr '\n' ' '))" || { echo "WRONG planted $m not caught"; fail=1; }
done
[ $fail = 0 ] && echo "thash_check: AS EXPECTED" || echo "thash_check: NOT AS EXPECTED"; exit $fail
