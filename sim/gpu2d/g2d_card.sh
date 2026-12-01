#!/bin/bash
# sim/gpu2d/g2d_card.sh OLD_TREE NEW_TREE BUILD [DEFS]: sim/gpu2d/g2d_eq.sh at the v45e card's gpu2d parameters, between two
# trees (no git): tb_gpu2d's report lines (output hash of every pixel and capture write with its clock, fill/stall
# counts) on the built-in scenes and the census dumps, with and without VRAM jitter, must be the same.
# DEFS: e.g. +define+G2D_X_MUT for the new tree (a mutant); OB: the old build directory (kept, shared between runs);
# FIRST: stop at the first difference (mutant runs). The card's parameters: core_top_ds / nds_top / nds_disp at v45e
set -e
O=$1; N=$2; B=$3; D=${4:-}
V=${VERILATOR:-build/tools/oss-cad-suite/bin/verilator}
CARD="-GPERSIST=1 -GOAM_CPU=1 -GWST_RF=1 -GTEX_IDXW=7 -GOTEX_IDXW=7 -GOPFT=1 -GMOSAIC=0 -GCAPTURE=1 -GTAG_MLAB=1 -GCFL=1 -GAMF=0 -GTHASH=0 -GCBD=1 -GER=0 -GCWF=0 -GWSPLIT=3"
FILES="rtl/gpu2d/gpu2d_pkg.sv rtl/ds/nds_ram.sv rtl/gpu2d/gpu2d_ram.sv rtl/gpu2d/gpu2d_cache.sv rtl/gpu2d/gpu2d_bg.sv rtl/gpu2d/gpu2d_obj.sv rtl/gpu2d/gpu2d.sv"
VF="--cc --exe --build -j ${J:-6} -O3 --x-assign fast --x-initial fast -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL --top-module gpu2d $CARD"
MEL=${MELONDS:-/home/user/Git/NDS_Pocket/references/melonDS}
mk() {   # mk TREE OUT EXTRA
  local f="" x; for x in $FILES; do f="$f $1/$x"; done
  [ -x $2/obj/Vgpu2d ] && [ -z "$4" ] || make -s -C $N VERILATOR=$V MELONDS=$MEL G2D_BUILD=$2 G2D_RTL="$f" G2D_VFLAGS="$VF $3" $2/obj/Vgpu2d
}
OB=${OB:-$B/old}; [ -n "$REBUILD_OLD" ] && rm -rf $OB
mk $O $OB ""
rm -rf $B/new; mk $N $B/new "$D" force
DUMPS=${G2D_DUMPS:-$(ls /home/user/Git/NDS_Pocket/build/census/gpu2d/*.g2d)}
set +e; fail=0
for args in "--scenes" "--scenes --jitter 20" $(for d in $DUMPS; do echo "--dump:$d" "--dump:$d:--jitter:20"; done); do
  a=$(echo "$args" | tr ':' ' ')
  o=$($OB/obj/Vgpu2d $a 2>/dev/null | grep -E "^(PASS|FAIL) ")
  n=$($B/new/obj/Vgpu2d $a 2>/dev/null | grep -E "^(PASS|FAIL) ")
  if [ -n "$o" ] && [ "$o" = "$n" ]; then echo "same  $a: $(echo "$n" | wc -l) runs, $(echo "$n" | grep -c '^PASS') PASS, hashes $(echo "$n" | sed 's/.*out \([0-9a-f]*\).*/\1/' | md5sum | cut -c1-12)"
  else echo "DIFF  $a"; diff <(echo "$o") <(echo "$n") | head -6; fail=1; [ -n "$FIRST" ] && exit 1; fi
done
exit $fail
