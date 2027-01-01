#!/bin/bash
# sim/gpu2d/vrl_check.sh BUILD [REF]: gpu2d_bg VRL (nds_top G2D_VRL) at the card's 2D parameters, on tb_gpu2d, against REF's 2D
# engine (daa69c02f, NDSPlay090). off = VRL 0: every pixel and capture write in the same clock as REF. p1 = VRL 1, p2 = VRL 8
# (K 4), on = VRL 9: the same pictures (hash without clocks) in every built-in scene, with and without jitter, and in the
# census dumps. win = VRL 16 (only the 2 KB written turn volatile): the same. Two planted bugs, one a part, and three of win must each change a picture. Then the blocks read a frame in the vol-* scenes.
cd "$(dirname "$0")/../.."; T=$PWD; B=${1:?BUILD}; REF=${2:-daa69c02f}; mkdir -p "$B"; B=$(realpath "$B"); fail=0
V=${VERILATOR:-/home/user/Git/NDS_Pocket/tools/verilator-locked}
MEL=${MELONDS:-/home/user/Git/NDS_Pocket/references/melonDS}
FILES="rtl/gpu2d/gpu2d_pkg.sv rtl/ds/nds_ram.sv rtl/gpu2d/gpu2d_ram.sv rtl/gpu2d/gpu2d_cache.sv rtl/gpu2d/gpu2d_bg.sv rtl/gpu2d/gpu2d_obj.sv rtl/gpu2d/gpu2d.sv"
CARD="-GPERSIST=1 -GOAM_CPU=1 -GWST_RF=1 -GTEX_IDXW=8 -GOTEX_IDXW=8 -GOPFT=1 -GMOSAIC=1 -GCAPTURE=1 -GTAG_MLAB=1 -GCFL=1 -GAMF=0 -GTHASH=4 -GEHASH=1 -GCBD=1 -GER=0 -GCWF=0 -GWSPLIT=3 -GSZR=1 -GCBQ=1 -GPFN=1 -GOMQ=1 -GLBX=1"
VF="--cc --exe --build -j ${J:-6} -O3 --x-assign fast --x-initial fast -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL --top-module gpu2d $CARD"
mk() {   # NAME TREE PARAMS
  local f="" x; for x in $FILES; do f="$f $2/$x"; done
  make -s -f sim/gpu2d/gpu2d.mk VERILATOR=$V MELONDS=$MEL G2D_BUILD=$B/$1 G2D_RTL="$f" G2D_VFLAGS="$VF $3" $B/$1/obj/Vgpu2d || { echo "build $1 failed"; exit 2; }
}
if [ "${PHASE:-all}" != run ]; then
  for x in $FILES; do mkdir -p $B/ref.src/$(dirname $x); git show $REF:$x > $B/ref.src/$x; done
  mk ref $B/ref.src ""; mk off $T "-GVRL=0"; mk p1 $T "-GVRL=1"; mk p2 $T "-GVRL=8"; mk on $T "-GVRL=9"
  mk mut1 $T "-GVRL=1 +define+G2D_VRL_MUT1"; mk mut2 $T "-GVRL=9 +define+G2D_VRL_MUT2"
  mk win $T "-GVRL=16"; mk wmut1 $T "-GVRL=16 +define+G2D_VRW_MUT1"; mk wmut2 $T "-GVRL=16 +define+G2D_VRW_MUT2"; mk wmut3 $T "-GVRL=16 +define+G2D_VRW_MUT3"
fi
[ "${PHASE:-all}" = build ] && exit 0
RUNS="--scenes|--scenes --jitter 20"; for d in ${G2D_DUMPS-$(ls /home/user/Git/NDS_Pocket/build/census/gpu2d/*.g2d)}; do RUNS="$RUNS|--dump $d"; done
pic() { sed -E 's/^(PASS|FAIL) +([^ ]+) .* diff +([0-9]+) .* pix ([0-9a-f]+).*/\2 \3 \4/'; }
IFS='|'; for a in $RUNS; do IFS=' '
  for n in ref off p1 p2 on win; do $B/$n/obj/Vgpu2d $a > $B/$n.out 2>&1; echo "exit $?" >> $B/$n.out; grep -E "^(PASS|FAIL) +[^ ]+ +lines" $B/$n.out > $B/$n.res; done
  [ -s $B/ref.res ] || { echo "WRONG $a: no result: $(tail -2 $B/ref.out)"; fail=1; }
  cmp -s $B/ref.res $B/off.res && echo "same  off $a: $(wc -l < $B/off.res) runs, clock for clock; $(grep -c ^PASS $B/ref.res) as the golden renderer" || { echo "DIFF  off $a"; fail=1; }
  for n in p1 p2 on win; do
    cmp -s <(pic < $B/ref.res) <(pic < $B/$n.res) && echo "same  $n $a: the same pictures" || { echo "DIFF  $n $a: $(diff <(pic < $B/ref.res) <(pic < $B/$n.res) | grep '^>' | head -5 | tr '\n' ' ')$(grep -m1 -i "error\|fatal" $B/$n.out)"; fail=1; }
  done
IFS='|'; done; IFS=' '
$B/on/obj/Vgpu2d --scenes 2> /dev/null | pic > $B/on.pic
for m in mut1 mut2 wmut1 wmut2 wmut3; do
  $B/$m/obj/Vgpu2d --scenes 2> /dev/null | pic | diff $B/on.pic - | grep '^>' | grep -v "^> \(PASS\|FAIL\):" > $B/$m.dif
  [ -s $B/$m.dif ] && echo "ok    planted $m caught: $(wc -l < $B/$m.dif) runs differ ($(awk '{print $2}' $B/$m.dif | head -12 | tr '\n' ' '))" || { echo "WRONG planted $m not caught"; fail=1; }
done
echo "blocks read in each of the six frames:"
for n in off p1 p2 on win; do G2D_FRAMES=1 $B/$n/obj/Vgpu2d --scenes --only vol- 2> /dev/null | grep -E "vol-(none|once-a|once-b|few|stream)" | sed -E "s/^(PASS|FAIL) +([^ ]+) .*frames(.*)/  $n \1 \2\3/"; done
[ $fail = 0 ] && echo "vrl_check: AS EXPECTED" || echo "vrl_check: NOT AS EXPECTED"; exit $fail
