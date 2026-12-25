#!/bin/bash
# sim/gpu3d/g3d_eq.sh BUILD OLD_TREE [OLD_GDEFS] [NEW_GDEFS] [NEW_VDEFS]: clock-exact equivalence of this tree's rtl/gpu3d
# raster against OLD_TREE's at the card's raster parameters (g3d_rel.sh CARD with FEAT_EDGE 1, FEAT_SHADOW 1: the lean
# EDL final pass, no AA / lower layer). Both run the same six scene sets as g3d_edl.sh (built-in, --lat 6, 2 x 300
# random, the cache2 timing, the hwref cap3d scenes) with G3D_HASH=1 (every pixel out and texture/palette request
# with its clock) and G3D_FEATSAME=1; every report line (verdict, cycles, hash) must be the same. OLD_GDEFS/NEW_GDEFS:
# -G overrides per side (default -GLB1=2, the card's before NDSPlay059; LB1 must be given on each side); NEW_VDEFS: a planted mutant (+define+...). NOBUILD_OLD=1 keeps BUILD/old.
set -e
B=$1; O=$2; GO=${3:--GLB1=2}; GN=${4:--GLB1=2}; D=${5:-}; N=$(cd "$(dirname "$0")/../.." && pwd); cd $N
V=${VERILATOR:-build/tools/oss-cad-suite/bin/verilator}
CARD=$(sed -n 's/^CARD="\(.*\)"$/\1/p' sim/gpu3d/g3d_rel.sh | sed 's/\${FOG:-1}/1/; s/\${TOON:-1}/1/; s/-GFEAT_EDGE=0/-GFEAT_EDGE=1/; s/-GFEAT_SHADOW=0/-GFEAT_SHADOW=1/; s/ -GLB1=2//')
G=$N/build/gpu3d/golden
make -s MELONDS=${MELONDS:-/home/user/Git/NDS_Pocket/references/melonDS} build/gpu3d/golden/GPU3D_Soft.cpp >/dev/null
mk() {  # mk SIDE RTL_DIR GDEFS VDEFS
  local R=$2; rm -rf $B/$1/obj; mkdir -p $B/$1
  nice -n 10 $V --cc --exe --build -j 8 -O3 --x-assign fast --x-initial fast -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL $CARD $3 $4 \
    --Mdir $B/$1/obj --top-module gpu3d_raster \
    -CFLAGS "-std=c++20 -O2 -DDS_RULE_TOON -DDS_RULE_HILITE -DDS_RULE_LIN17 -DDS_RULE_LINZ -DDS_RULE_YPERSP -DDS_RULE_XPERSP16 -DDS_RULE_AACOV -DDS_RULE_AAYCOV -DDS_RULE_TEXRND -DDS_RULE_ZFACE -DDS_RULE_TEX4X4 -I$N/sim/gpu3d -I$N/sim/gpu3d/melonds_shim -I$G" \
    $R/gpu3d_pkg.sv $R/gpu3d_div4.sv $R/gpu3d_ram.sv $R/gpu3d_edge.sv $R/gpu3d_front.sv $R/gpu3d_fpass.sv $R/gpu3d_raster.sv \
    $N/sim/gpu3d/tb_gpu3d.cpp $N/sim/gpu3d/golden.cpp $N/sim/gpu3d/scenes.cpp $G/GPU3D_Soft.cpp > $B/$1/verilator.log 2>&1 || { grep -E "%Error|error:" $B/$1/verilator.log | head -20; exit 2; }
}
[ -n "$NOBUILD_OLD" ] && [ -x $B/old/obj/Vgpu3d_raster ] || mk old $O/rtl/gpu3d "$GO" ""
mk new $N/rtl/gpu3d "$GN" "$D"
mkdir -p $B/hwref; [ -n "$(ls $B/hwref/*.scn 2>/dev/null)" ] || tar -C $B/hwref --zstd -xf sim/gpu3d/hwref-cap3d.tar.zst
export G3D_FEATSAME=1 G3D_PACKC=1 G3D_HASH=1; set +e; bad=0
SETS=("" "--lat 6" "--random 300 --seed 7" "--random 300 --seed 11 --lat 4" "--cache2 --cache 23 --cache-occ 12" "$(for f in $B/hwref/*.scn; do printf -- '--scene %s ' $f; done)")
pids=()
for s in old new; do for k in 0 1 2 3 4 5; do
  nice -n 10 $B/$s/obj/Vgpu3d_raster --out $B/$s --feat-off "aa lower" ${SETS[$k]} > $B/$s/raw$k.txt 2>&1 & pids+=($!)
done; done
wait "${pids[@]}"
for k in 0 1 2 3 4 5; do
  o=$(grep -E '^(ok|FAIL) ' $B/old/raw$k.txt); n=$(grep -E '^(ok|FAIL) ' $B/new/raw$k.txt)
  eo=$(grep -c Error $B/old/raw$k.txt); en=$(grep -c Error $B/new/raw$k.txt)
  if [ -n "$o" ] && [ "$o" = "$n" ] && [ $en = $eo ]; then
    echo "same [set$k $(echo "${SETS[$k]}" | cut -c1-34)] $(echo "$n" | grep -c '^ok ') ok, $(echo "$n" | grep -c '^FAIL ') FAIL, errors $en, $(echo "$n" | md5sum | cut -c1-12)"
  else
    bad=1; echo "DIFF [set$k $(echo "${SETS[$k]}" | cut -c1-34)] errors old $eo new $en, lines differing $(diff <(echo "$o") <(echo "$n") | grep -c '^>')"
    diff <(echo "$o") <(echo "$n") | head -${SHOW:-4}; grep -m2 Error $B/new/raw$k.txt
  fi
done
[ $bad = 0 ] && echo "EQ SAME" || echo "EQ DIFF"; exit $bad
