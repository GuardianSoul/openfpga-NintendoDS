#!/bin/bash
# sim/gpu3d/g3d_edl.sh BUILD [VDEFS]: edge marking on the lean final pass (gpu3d_raster EDL): tb_gpu3d at the card's raster
# parameters with FEAT_EDGE 1 and FEAT_SHADOW 1 (SHADOW=0: none), every pixel against melonDS's renderer with the DS rules (no AA or lower
# layer), on the built-in scenes, random ones, the same with a rear-plane bitmap (--rear) and the hwref cap3d scenes. VDEFS: a mutant (+define+G3D_EDL_MUT1 / 2)
set -e
B=$1; D=${2:-}; N=$(cd "$(dirname "$0")/../.." && pwd); cd $N
V=${VERILATOR:-build/tools/oss-cad-suite/bin/verilator}
CARD=$(sed -n 's/^CARD="\(.*\)"$/\1/p' sim/gpu3d/g3d_rel.sh | sed 's/\${FOG:-1}/1/; s/\${TOON:-1}/1/; s/-GFEAT_EDGE=0/-GFEAT_EDGE=1/; '"s/-GFEAT_SHADOW=0/-GFEAT_SHADOW=${SHADOW:-1} -GFEAT_REAR=1/")
G=$N/build/gpu3d/golden
make -s MELONDS=${MELONDS:-/home/user/Git/NDS_Pocket/references/melonDS} build/gpu3d/golden/GPU3D_Soft.cpp >/dev/null
rm -rf $B/obj; mkdir -p $B/hwref; R=rtl/gpu3d
nice -n 10 $V --cc --exe --build -j 8 -O3 --x-assign fast --x-initial fast -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL $CARD $D \
  --Mdir $B/obj --top-module gpu3d_raster \
  -CFLAGS "-std=c++20 -O2 -DDS_RULE_TOON -DDS_RULE_HILITE -DDS_RULE_LIN17 -DDS_RULE_LINZ -DDS_RULE_YPERSP -DDS_RULE_XPERSP16 -DDS_RULE_AACOV -DDS_RULE_AAYCOV -DDS_RULE_TEXRND -DDS_RULE_ZFACE -DDS_RULE_TEX4X4 -I$N/sim/gpu3d -I$N/sim/gpu3d/melonds_shim -I$G" \
  $R/gpu3d_pkg.sv $R/gpu3d_div4.sv $R/gpu3d_ram.sv $R/gpu3d_edge.sv $R/gpu3d_front.sv $R/gpu3d_fpass.sv $R/gpu3d_raster.sv \
  $N/sim/gpu3d/tb_gpu3d.cpp $N/sim/gpu3d/golden.cpp $N/sim/gpu3d/scenes.cpp $G/GPU3D_Soft.cpp > $B/verilator.log 2>&1 || { grep -E "%Error|error:" $B/verilator.log | head -20; exit 2; }
[ -n "$(ls $B/hwref/*.scn 2>/dev/null)" ] || tar -C $B/hwref --zstd -xf sim/gpu3d/hwref-cap3d.tar.zst
export G3D_FEATSAME=1 G3D_PACKC=1; set +e; bad=0
for a in "" "--lat 6" "--random 300 --seed 7" "--random 300 --seed 11 --lat 4" "--cache2 --cache 23 --cache-occ 12" "--rear 5" "--rear 6 --random 200 --seed 3 --lat 5" "--rear 7 --random 60 --seed 9 --cache2 --cache 23 --cache-occ 12" "$(for f in $B/hwref/*.scn; do printf -- '--scene %s ' $f; done)"; do
  o=$(nice -n 10 $B/obj/Vgpu3d_raster --out $B --feat-off "aa $([ ${SHADOW:-1} = 1 ] || echo shadow) lower" $a 2>&1)
  ok=$(echo "$o" | grep -c '^ok '); f=$(echo "$o" | grep -c '^FAIL '); e=$(echo "$o" | grep -c 'Error')
  echo "[$(echo "$a" | cut -c1-34)] $ok ok, $f FAIL, $e errors"; [ $f = 0 ] && [ $e = 0 ] && [ $ok != 0 ] || { bad=1; echo "$o" | grep -E '^FAIL |Error' | head -${SHOW:-5}; }
done
[ $bad = 0 ] && echo "EDL PASS" || echo "EDL FAIL"; exit $bad
