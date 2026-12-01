#!/bin/bash
# sim/gpu3d/g3d_card.sh OLD_TREE NEW_TREE BUILD [VDEFS]: tb_gpu3d at the v45e card's raster parameters, OLD's rtl/gpu3d against
# NEW's (NEW's testbench for both): every run's report (cycles, the output hash of every pixel and texture/palette
# request with its clock, the golden diff count) on the built-in scenes, random scenes and the hwref cap3d scenes,
# with and without texel latency jitter, must be the same. VDEFS: e.g. +define+G3D_X_MUT for NEW (a mutant); OB: the
# old build directory (kept); FIRST: stop at the first difference; NRAND: random scenes per seed (300). The card's
# raster parameters: nds_gpu3d u_raster at v45e (core_top_ds / nds_top); G3D_PACKC: DS-packed vertex colours
set -e
O=$1; N=$2; B=$3; D=${4:-}
V=${VERILATOR:-build/tools/oss-cad-suite/bin/verilator}
CARD="-GQFE=0 -GAREA=0 -GTXD=5 -GPXD=5 -GFPSKIP=1 -GLLR=0 -GTRU=0 -GTRUL=1 -GFPCLR=1 -GNXB=0 -GVREG=1 -GDSHARE=0 -GLB2=0 -GEDEPTH=1 -GLOV=1 -GEDIV4=0 -GEDGE2=0 -GEP2=1 -GFDB=1 -GSPO=0 -GSPO_SL=3 -GSPOG=0 -GSPOG_N=2 -GFEAT_AA=0 -GFEAT_FOG=0 -GFEAT_ATEST=1 -GFEAT_TOON=0 -GFEAT_EDGE=0 -GFEAT_SHADOW=0 -GFEAT_LOWER=0 -GTR3=1 -GVYS_M10K=1 -GEDGE_W_PACK=1"
G=$N/build/gpu3d/golden
make -s -C $N MELONDS=${MELONDS:-/home/user/Git/NDS_Pocket/references/melonDS} build/gpu3d/golden/GPU3D_Soft.cpp >/dev/null
mk() {   # mk TREE OUT DEFS
  local R=$1/rtl/gpu3d
  mkdir -p $2
  $V --cc --exe --build -j ${J:-6} -O3 --x-assign fast --x-initial fast -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL $CARD $3 \
    --Mdir $2/obj --top-module gpu3d_raster \
    -CFLAGS "-std=c++20 -O2 -DDS_RULE_TOON -DDS_RULE_HILITE -DDS_RULE_LIN17 -DDS_RULE_LINZ -DDS_RULE_YPERSP -DDS_RULE_XPERSP16 -DDS_RULE_AACOV -DDS_RULE_AAYCOV -DDS_RULE_TEXRND -DDS_RULE_ZFACE -DDS_RULE_TEX4X4 -I$N/sim/gpu3d -I$N/sim/gpu3d/melonds_shim -I$G" \
    $R/gpu3d_pkg.sv $R/gpu3d_div4.sv $R/gpu3d_ram.sv $R/gpu3d_edge.sv $R/gpu3d_front.sv $R/gpu3d_fpass.sv $R/gpu3d_raster.sv \
    $N/sim/gpu3d/tb_gpu3d.cpp $N/sim/gpu3d/golden.cpp $N/sim/gpu3d/scenes.cpp $G/GPU3D_Soft.cpp > $2/verilator.log 2>&1 || { tail -20 $2/verilator.log; exit 2; }
}
OB=${OB:-$B/old}; [ -x $OB/obj/Vgpu3d_raster ] && [ -z "$REBUILD_OLD" ] || mk $O $OB ""
rm -rf $B/new; mk $N $B/new "$D"
mkdir -p $B/hwref; [ -n "$(ls $B/hwref/*.scn 2>/dev/null)" ] || tar -C $B/hwref --zstd -xf $N/sim/gpu3d/hwref-cap3d.tar.zst
HW=$(for f in $B/hwref/*.scn; do printf -- '--scene:%s:' $f; done)
set +e; fail=0
for args in "" "--lat:6" "--random:${NRAND:-300}:--seed:7" "--random:${NRAND:-300}:--seed:11:--lat:4" "--cache2:--cache:23:--cache-occ:12" "$HW"; do
  a=$(echo "$args" | tr ':' ' ')
  o=$(G3D_PACKC=1 G3D_HASH=1 $OB/obj/Vgpu3d_raster --out $B $a 2>&1 | grep -E "^(ok|FAIL) |^ +late|cache")
  n=$(G3D_PACKC=1 G3D_HASH=1 $B/new/obj/Vgpu3d_raster --out $B $a 2>&1 | grep -E "^(ok|FAIL) |^ +late|cache")
  tag=$(echo "$a" | cut -c1-40)
  if [ -n "$o" ] && [ "$o" = "$n" ]; then echo "same  [$tag]: $(echo "$n" | grep -cE '^(ok|FAIL) ') scenes, hashes $(echo "$n" | md5sum | cut -c1-12)"
  else echo "DIFF  [$tag]"; diff <(echo "$o") <(echo "$n") | head -6; fail=1; [ -n "$FIRST" ] && exit 1; fi
done
exit $fail
