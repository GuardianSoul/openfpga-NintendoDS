#!/bin/bash
# sim/gpu2d/ohash_check.sh BUILD [REF]: gpu2d_obj OHASH 6 (nds_top G2D_OHASH) at the card's parameters, on tb_gpu2d, against REF's 2D
# engine. OHASH 0 = every pixel and capture write in the same clock; OHASH 6 = the same pictures (hash without clocks), block reads
# and late lines (a side's two jobs over 4,260 clocks) of both printed. Scenes: the built-in ones (wide64-*: 64-wide OBJs 8 to
# 128 KB apart, turned bitmaps), at 16 and 21 clocks a block, and G2D_DUMPS. Three planted bugs in the index and tag, each must
# change a picture. No saved scene and no wide64 scene may have more late lines with 6 than with 0, nor the random scenes in total.
# PHASE=build|run|all.
cd "$(dirname "$0")/../.."; T=$PWD; B=${1:?BUILD}; REF=${2:-d5ddde635}; mkdir -p "$B"; B=$(realpath "$B"); fail=0
V=${VERILATOR:-/home/user/Git/NDS_Pocket/tools/verilator-locked}
MEL=${MELONDS:-/home/user/Git/NDS_Pocket/references/melonDS}
FILES="rtl/gpu2d/gpu2d_pkg.sv rtl/ds/nds_ram.sv rtl/gpu2d/gpu2d_ram.sv rtl/gpu2d/gpu2d_cache.sv rtl/gpu2d/gpu2d_bg.sv rtl/gpu2d/gpu2d_obj.sv rtl/gpu2d/gpu2d.sv"
CARD="-GPERSIST=1 -GOAM_CPU=1 -GWST_RF=1 -GTEX_IDXW=8 -GOTEX_IDXW=8 -GOPFT=1 -GMOSAIC=1 -GCAPTURE=1 -GTAG_MLAB=1 -GCFL=1 -GAMF=0 -GTHASH=5 -GEHASH=1 -GCBD=1 -GER=0 -GCWF=0 -GWSPLIT=3 -GVRL=16 -GSZR=1 -GCBQ=1 -GPFN=1 -GOMQ=1 -GLBX=1 -GGLF=1 -GRMP=1 -GORW=1 -GOBW=1 -GPALH=3"
VF="--cc --exe --build -j ${J:-6} -O3 --x-assign fast --x-initial fast -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL --top-module gpu2d $CARD"
mk() {   # NAME TREE PARAMS
  local f="" x; for x in $FILES; do f="$f $2/$x"; done
  nice -n 10 make -s -f sim/gpu2d/gpu2d.mk VERILATOR=$V MELONDS=$MEL G2D_BUILD=$B/$1 G2D_RTL="$f" G2D_VFLAGS="$VF $3" $B/$1/obj/Vgpu2d || { echo "build $1 failed"; exit 2; }
}
mut() {  # NAME 's/../../' : a copy of the cache with one planted bug
  local x; for x in $FILES; do mkdir -p $B/$1.src/$(dirname $x); cp $x $B/$1.src/$x; done
  sed -i -e "$2" $B/$1.src/rtl/gpu2d/gpu2d_cache.sv
  cmp -s rtl/gpu2d/gpu2d_cache.sv $B/$1.src/rtl/gpu2d/gpu2d_cache.sv && { echo "planted bug $1 changed nothing"; exit 2; }
  mk $1 $B/$1.src -GOHASH=6
}
MUTS="idx_b7 idx_b3 tag_eng"
if [ "${PHASE:-all}" != run ]; then
  for x in $FILES; do mkdir -p $B/ref.src/$(dirname $x); git show $REF:$x > $B/ref.src/$x; done
  mk ref $B/ref.src ""; mk off $T -GOHASH=0; mk on $T -GOHASH=6
  mut idx_b7  "/HASH == 6) return/s/b\[9\] ^ b\[7\]/b[9]/"                # b[7] in neither index nor tag: blocks 4 KB apart are one
  mut idx_b3  "/HASH == 6) return/s/b\[9\] ^ b\[3\]/b[9]/"                # b[3] likewise: blocks 256 bytes apart
  mut tag_eng "s/return TW'({b\[14\], b\[VLO-1:IDXW\]});/return TW'({HASH != 6 \&\& b[14], b[VLO-1:IDXW]});/"   # the tag without the engine
fi
[ "${PHASE:-all}" = build ] && exit 0
RUNS="--scenes|--scenes --dcyc 21|--scenes --jitter 20"
for d in ${G2D_DUMPS-$(ls /home/user/Git/NDS_Pocket/build/census/gpu2d/*.g2d /home/user/Git/NDS_Pocket/build/census/gpu2d19/*.g2d)}; do RUNS="$RUNS|--dump $d|--dump $d --dcyc 21"; done
pic() { sed -E 's/^(PASS|FAIL) +([^ ]+) .* diff +([0-9]+) .* pix ([0-9a-f]+).*/\2 \3 \4/'; }
sum() { sed -E 's/.*fills +([0-9]+).*/\1/' $1 | awk '{n += $1} END {print n}'; }
late() { grep "^  slow" $1 | sed -E 's/^  slow ([^ ]+) line ([0-9]+): bg ([0-9]+) obj ([0-9]+);.*/\1 \3 \4/' | awk -v c=$2 '$c > 4260 {n[$1]++} END {for (s in n) print s, n[s]}' | sort; }
export B G2D_SLOW=4260; k=0; list=""; IFS='|'; for a in $RUNS; do k=$((k + 1)); for n in ref off on; do list="$list$n $k $a
"; done; done; IFS=' '; for m in $MUTS; do list="$list$m 0 --scenes
"; done     # every run first, JOBS (2) at a time
printf '%s' "$list" | xargs -P ${JOBS:-2} -L 1 sh -c 'n=$0; k=$1; shift; nice -n 10 $B/$n/obj/Vgpu2d "$@" > $B/$n.$k.out 2> $B/$n.$k.err; echo "exit $?" >> $B/$n.$k.out'
k=0; IFS='|'; for a in $RUNS; do IFS=' '; k=$((k + 1)); s=$(echo "$a" | sed -E 's#/[^ ]*/##')
  for n in ref off on; do grep -E "^(PASS|FAIL) +[^ ]+ +lines" $B/$n.$k.out > $B/$n.res; late $B/$n.$k.err 2 > $B/$n.lb; late $B/$n.$k.err 3 > $B/$n.lo; done
  [ -s $B/ref.res ] || { echo "WRONG $s: no result: $(tail -2 $B/ref.$k.out)"; fail=1; }
  cmp -s $B/ref.res $B/off.res && o="off: clock for clock" || { o="DIFF off"; fail=1; }
  if cmp -s <(pic < $B/ref.res) <(pic < $B/on.res); then p="on: the same pictures"; else p="DIFF on: $(diff <(pic < $B/ref.res) <(pic < $B/on.res) | grep '^>' | head -3 | tr '\n' ' ')$(grep -m1 -i "error\|fatal" $B/on.$k.err)"; fail=1; fi
  more=0; w=$(join -a 2 -e 0 -o 0,1.2,2.2 $B/ref.lo $B/on.lo | awk '$3 > $2 {print $1 ": " $2 " -> " $3}'); [ -n "$w" ] && { p="$p; more late OBJ lines: $(echo $w)"; more=1; }
  w=$(join -a 2 -e 0 -o 0,1.2,2.2 $B/ref.lb $B/on.lb | awk '$3 > $2 {print $1 ": " $2 " -> " $3}'); [ -n "$w" ] && { p="$p; more late BG lines: $(echo $w)"; more=1; }
  # a saved scene and the wide64 scenes may not have one more late line; the built-in random scenes (any address and size) only not in total
  tot() { awk '{n += $2} END {print n + 0}' $B/$1; }
  case "$a" in --dump*) [ $more = 1 ] && { p="WRONG $p"; fail=1; } ;;
    *) grep -q "late OBJ lines:.*wide64" <<< "$p" && { p="WRONG $p"; fail=1; }
       [ $(tot on.lo) -gt $(tot ref.lo) ] || [ $(tot on.lb) -gt $(tot ref.lb) ] && { p="WRONG total: $p"; fail=1; } ;; esac
  echo "$s: $(wc -l < $B/on.res) runs; $o; $p; blocks $(sum $B/ref.res) -> $(sum $B/on.res); late OBJ $(awk '{n += $2} END {print n + 0}' $B/ref.lo) -> $(awk '{n += $2} END {print n + 0}' $B/on.lo), BG $(awk '{n += $2} END {print n + 0}' $B/ref.lb) -> $(awk '{n += $2} END {print n + 0}' $B/on.lb)"
IFS='|'; done; IFS=' '
res() { grep -E "^(PASS|FAIL) +[^ ]+ +lines" "$1" | pic; }; res $B/on.1.out > $B/on.pic
for m in $MUTS; do
  res $B/$m.0.out | diff $B/on.pic - | grep "^>" > $B/$m.dif
  [ -s $B/$m.dif ] && echo "ok    planted $m caught: $(wc -l < $B/$m.dif) runs differ ($(awk '{print $2}' $B/$m.dif | head -4 | tr '\n' ' '))" || { echo "WRONG planted $m not caught"; fail=1; }
done
[ $fail = 0 ] && echo "ohash_check: AS EXPECTED" || echo "ohash_check: NOT AS EXPECTED"; exit $fail
