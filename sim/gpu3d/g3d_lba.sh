#!/bin/bash
# sim/gpu3d/g3d_lba.sh BUILD [VDEFS]: anti-aliasing with the lower layer (gpu3d_raster LBA, the lean final pass) at the
# card's raster parameters with every feature on (FEAT_AA, FEAT_LOWER, FEAT_EDGE, FEAT_SHADOW, FEAT_FOG, FEAT_TOON 1),
# every pixel against melonDS's renderer with the DS rules and its lower layer (no --feat-off), on the built-in
# scenes, --lat 6, 300 + 300 random, the core's cache2 timing and the hwref cap3d scenes. LB1 / TR3 (default 2 / 1):
# LB1=0 TR3=0 is the reference route (the four-slot pass with its own lower layer). Each set's report lines without
# clocks (verdict, scene, polygons, differing pixels, G3D_FHASH: the frame's hash) go to BUILD/set<k>.txt, so two
# builds compare with diff. VDEFS: a mutant (+define+G3D_LBA_MUT1 ...). The six sets run at once (nice 10).
# RTL_TREE: take rtl/gpu3d from that tree (e.g. an older commit's, this tree's testbench); HASH=1: G3D_HASH too (every
# pixel and texture/palette request with its clock: clock-exact comparisons); AA=0: the card's route before LBA
# (FEAT_AA, FEAT_LOWER 0: EDL, the golden with --feat-off "aa lower" and G3D_FEATSAME). REAR=1: FEAT_REAR 1 (the card's
# rear-plane bitmap) and two more sets with a bitmap (--rear, as g3d_edl.sh), set6 and set7. EXTRA: other parameters
# (EXTRA="-GTXD=0 -GPXD=0 -GEQT=32 -GEQP=16 -GEQW=5 -GEQWP=5"). TCP=1: the texels from the core's cache pair (nds_g3d_tcp,
# TQL / PQL its queues, TCPDEFS its planted bugs) with flushes and restarted frames (tb_gpu3d.cpp TCPAIR)
set -e
B=$1; D=${2:-}; N=$(cd "$(dirname "$0")/../.." && pwd); cd $N
V=${VERILATOR:-build/tools/oss-cad-suite/bin/verilator}
LB1=${LB1:-2}; TR3=${TR3:-1}; AA=${AA:-1}; REAR=${REAR:-0}
CARD=$(sed -n 's/^CARD="\(.*\)"$/\1/p' sim/gpu3d/g3d_rel.sh | sed 's/\${FOG:-1}/1/; s/\${TOON:-1}/1/; s/-GFEAT_EDGE=0/-GFEAT_EDGE=1/; s/-GFEAT_SHADOW=0/-GFEAT_SHADOW=1/; '"s/-GFEAT_AA=0/-GFEAT_AA=$AA/; s/-GFEAT_LOWER=0/-GFEAT_LOWER=$AA/; s/-GTR3=1/-GTR3=$TR3/; s/-GLB1=2/-GLB1=$LB1/")
[ $REAR = 1 ] && CARD="$CARD -GFEAT_REAR=1"
for x in $EXTRA; do CARD="$(echo "$CARD" | sed "s/${x%%=*}=[0-9]*//g") $x"; done
FO=(); [ $AA = 1 ] || { FO=(--feat-off "aa lower"); export G3D_FEATSAME=1; }
G=$N/build/gpu3d/golden
make -s MELONDS=${MELONDS:-/home/user/Git/NDS_Pocket/references/melonDS} build/gpu3d/golden/GPU3D_Soft.cpp >/dev/null
mkdir -p $B/hwref; R=${RTL_TREE:-$N}/rtl/gpu3d
if [ -z "$NOBUILD" ]; then
rm -rf $B/obj; TF=; TL=()
if [ "$TCP" = 1 ]; then
  mkdir -p $B/obt; B1=$(cd $B && pwd)
  sed -n '/^module nds_g3d_tc[pqdrh]\b/,/^endmodule/p' ${RTL_TREE:-$N}/rtl/ds/nds_gpu3d.sv > $B/tcp.sv
  nice -n 10 $V --cc --build -j 8 -O3 --x-assign fast --x-initial fast --assert -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -GTQL=${TQL:-5} -GPQL=${PQL:-5} $TCPDEFS \
    --Mdir $B/obt --top-module nds_g3d_tcp $R/gpu3d_ram.sv $B/tcp.sv > $B/verilator_tcp.log 2>&1 || { grep -E "%Error|error:" $B/verilator_tcp.log | head -20; exit 2; }
  TF="-DTCPAIR -I$B1/obt"; TL=(-LDFLAGS "$B1/obt/Vnds_g3d_tcp__ALL.a")
fi
nice -n 10 $V --cc --exe --build -j 8 -O3 --x-assign fast --x-initial fast -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL $CARD $D \
  --Mdir $B/obj --top-module gpu3d_raster \
  -CFLAGS "-std=c++20 -O2 -DDS_RULE_TOON -DDS_RULE_HILITE -DDS_RULE_LIN17 -DDS_RULE_LINZ -DDS_RULE_YPERSP -DDS_RULE_XPERSP16 -DDS_RULE_AACOV -DDS_RULE_AAYCOV -DDS_RULE_TEXRND -DDS_RULE_ZFACE -DDS_RULE_TEX4X4 -I$N/sim/gpu3d -I$N/sim/gpu3d/melonds_shim -I$G $TF" "${TL[@]}" \
  $R/gpu3d_pkg.sv $R/gpu3d_div4.sv $R/gpu3d_ram.sv $R/gpu3d_edge.sv $R/gpu3d_front.sv $R/gpu3d_fpass.sv $R/gpu3d_raster.sv \
  $N/sim/gpu3d/tb_gpu3d.cpp $N/sim/gpu3d/golden.cpp $N/sim/gpu3d/scenes.cpp $G/GPU3D_Soft.cpp > $B/verilator.log 2>&1 || { grep -E "%Error|error:" $B/verilator.log | head -20; exit 2; }
fi
[ -n "$(ls $B/hwref/*.scn 2>/dev/null)" ] || tar -C $B/hwref --zstd -xf sim/gpu3d/hwref-cap3d.tar.zst
export G3D_PACKC=1 G3D_FHASH=1; [ "$TCP" = 1 ] && export TCABORT=${TCABORT:-1}; [ -n "$HASH" ] && export G3D_HASH=1; set +e; bad=0
SETS=("" "--lat 6" "--random 300 --seed 7" "--random 300 --seed 11 --lat 4" "--cache2 --cache 23 --cache-occ 12" "$(for f in $B/hwref/*.scn; do printf -- '--scene %s ' $f; done)")
[ $REAR = 1 ] && SETS+=("--rear 5" "--rear 6 --random 200 --seed 3 --lat 5")
pids=()
for k in "${!SETS[@]}"; do
  nice -n 10 $B/obj/Vgpu3d_raster --out $B "${FO[@]}" ${SETS[$k]} > $B/raw$k.txt 2>&1 &
  pids+=($!)
  [ -n "$JOBS" ] && while [ $(jobs -rp | wc -l) -ge $JOBS ]; do wait -n; done
done
wait "${pids[@]}"
for k in "${!SETS[@]}"; do
  o=$(cat $B/raw$k.txt); [ "$TCP" = 1 ] && echo "$o" | grep '^pair:'
  echo "$o" | grep -E '^(ok|FAIL) ' | sed 's/ cycles *[0-9]* / /' > $B/set$k.txt
  ok=$(echo "$o" | grep -c '^ok '); f=$(echo "$o" | grep -c '^FAIL '); e=$(echo "$o" | grep -c 'Error')
  echo "[set$k $(echo "${SETS[$k]}" | cut -c1-34)] $ok ok, $f FAIL, $e errors, frames $(md5sum < $B/set$k.txt | cut -c1-12)"
  [ $f = 0 ] && [ $e = 0 ] && [ $ok != 0 ] || { bad=1; echo "$o" | grep -E '^FAIL |Error' | head -${SHOW:-5}; }
done
[ $bad = 0 ] && echo "LBA PASS" || echo "LBA FAIL"; exit $bad
