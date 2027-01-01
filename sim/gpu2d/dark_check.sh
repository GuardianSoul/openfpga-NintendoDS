#!/bin/bash
# dark_check.sh REF BUILD: the screens' backlights in gpu2d (eng_dark) against the version at REF, at the card's parameters: with none,
# engine A's, engine B's and both screens dark the report lines of tb_gpu2d (a hash of every pixel and capture write with its clock)
# must be the same; the planted bug G2D_DARKQ_MUT (engine A's bit for both) must be caught.
set -e; cd "$(dirname "$0")/../.."; R=$1; B=$2; N=$PWD; mkdir -p $B/ref; git archive $R rtl | tar -x -C $B/ref
V=${VERILATOR:-build/tools/oss-cad-suite/bin/verilator}
CARD="-GPERSIST=1 -GOAM_CPU=1 -GWST_RF=1 -GTEX_IDXW=8 -GOTEX_IDXW=8 -GOPFT=1 -GMOSAIC=1 -GCAPTURE=1 -GTAG_MLAB=1 -GCFL=1 -GAMF=0 -GTHASH=4 -GEHASH=1 -GCBD=1 -GLBX=1 -GSZR=1 -GCBQ=1 -GOMQ=1 -GPFN=1 -GER=0 -GCWF=0 -GWSPLIT=3 -GVRL=16"
FILES="rtl/gpu2d/gpu2d_pkg.sv rtl/ds/nds_ram.sv rtl/gpu2d/gpu2d_ram.sv rtl/gpu2d/gpu2d_cache.sv rtl/gpu2d/gpu2d_bg.sv rtl/gpu2d/gpu2d_obj.sv rtl/gpu2d/gpu2d.sv"
VF="--cc --exe --build -j 6 -O3 --assert --x-assign fast --x-initial fast -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL --top-module gpu2d $CARD"
mk() { local f="" x; for x in $FILES; do f="$f $1/$x"; done; [ -x $2/obj/Vgpu2d ] || make -s -C $N VERILATOR=$V MELONDS=${MELONDS:-/home/user/Git/NDS_Pocket/references/melonDS} G2D_BUILD=$2 G2D_RTL="$f" G2D_VFLAGS="$VF $3" $2/obj/Vgpu2d; }
mk $B/ref $B/o ""; mk $N $B/n ""; mk $N $B/m "+define+G2D_DARKQ_MUT"
D=${G2D_DUMPS:-$(ls /home/user/Git/NDS_Pocket/build/census/gpu2d/*.g2d | head -4)}
one() { local k=$1 a P=$BASHPID; shift; for t in o n m; do G2D_DARK=$k $B/$t/obj/Vgpu2d "$@" > $B/$t-$k-$P.txt 2>&1 || true; done
  l() { grep -E "^(PASS|FAIL) " $B/$1-$k-$P.txt; }; a="$(l o)"; e=$(grep -c "%Error" $B/n-$k-$P.txt || true)
  echo "dark $k $(basename -- "${*: -1}"): $(echo "$a" | wc -l) runs, $([ -n "$a" ] && [ "$a" = "$(l n)" ] && [ "$e" = 0 ] && echo same || echo DIFFERENT), planted bug $([ "$a" = "$(l m)" ] && echo same || echo caught)"; }
for k in 0 1 2 3; do { one $k --scenes; for d in $D; do one $k --dump $d; done; } & done; wait
