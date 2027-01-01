#!/bin/sh
# nds_disp with its 2D engine (rtl/ds/nds_disp*.sv, rtl/gpu2d) against the
# version at REF, cycle by cycle (sim/ds/tb_disp_eq.cpp): the release's
# parameters (no mosaic, ext-palette tags in the data words, CPU OAM reads
# through the 2D engine, HURRY_AT), the defaults, and AR_RAM = 0, two
# seeds each. EQ_CFGS=full: every parameter as on the card (2026-12-23), for a REF that has them.
#   disp_eq.sh VERILATOR BUILD_DIR [REF] [RTL_ROOT]
# EQ_CYCLES (default 3,000,000: about three frames), EQ_CFGS (which configs),
# EQ_SEEDS (default "1 2"), NEWREF (a commit to test in place of the tree),
# EQ_ARGS (more tb_disp_eq arguments), EQ_VDEF (more Verilator arguments for
# the tree's build, e.g. +define+R168_MUT), EQ_ODEF (the same for REF's), EQ_J (build jobs, default 4).
# EQ_SELF=1: the tree on both sides (for the rule models in the bench top). nds_disp RPR and WYR (2026-12-31): sim/ds/disp_rpr.sh.
# Mutations: sim/ds/disp_eq_mutate.py. The layer enables are checked
# against the two-stage rule (R168 relaxed) in every run; the R168 relax
# against a version before it: EQ_ARGS="--en 0x1F" (see tb_disp_eq.cpp).
set -e
V=$1; B=$2; REF=${3:-669c40c9}; R=${4:-.}
FILES="rtl/gpu2d/gpu2d_pkg.sv rtl/ds/nds_ram.sv rtl/gpu2d/gpu2d_ram.sv rtl/gpu2d/gpu2d_cache.sv rtl/gpu2d/gpu2d_bg.sv
       rtl/gpu2d/gpu2d_obj.sv rtl/gpu2d/gpu2d.sv rtl/ds/nds_disp_refs.sv rtl/ds/nds_disp.sv"
mkdir -p $B/old
OLD=""; NEW=""
[ -n "$NEWREF" ] && mkdir -p $B/newsrc
for f in $FILES; do
  if [ -n "$EQ_SELF" ]; then cp $R/$f $B/old/$(basename $f); else git show $REF:$f > $B/old/$(basename $f); fi
  OLD="$OLD $B/old/$(basename $f)"
  if [ -n "$NEWREF" ]; then git show $NEWREF:$f > $B/newsrc/$(basename $f); NEW="$NEW $B/newsrc/$(basename $f)"
  else NEW="$NEW $R/$f"; fi
done
VF="--cc -O3 --x-assign fast --x-initial fast -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-CASEINCOMPLETE --top-module tb_disp_eq_top"
fail=0
for cfg in ${EQ_CFGS:-rel def noar}; do
  case $cfg in
    rel)  G="-GMOSAIC=0 -GTAG_MLAB=1 -GOAM_CPU=1 -GTEX_IDXW=6 -GHURRY_AT=2800" ;;
    def)  G="-GMOSAIC=1 -GTAG_MLAB=0 -GOAM_CPU=0 -GTEX_IDXW=7" ;;
    noar) G="-GAR_RAM=0 -GWST_RF=0 -GMOSAIC=1 -GTEX_IDXW=6" ;;
    full) G="-GMOSAIC=1 -GTAG_MLAB=1 -GOAM_CPU=1 -GTEX_IDXW=7 -GHURRY_AT=1 +define+TB_FULL" ;;   # every parameter as on the card
  esac
  d=$B/$cfg
  mkdir -p $d
  $V $VF $G --prefix Vold --build -j ${EQ_J:-4} $EQ_ODEF -Mdir $d/old $OLD sim/ds/tb_disp_eq_top.sv > $d/old.log 2>&1 || { grep -E "%Error" $d/old.log | head; exit 1; }
  [ -e $d/new/tb_disp_eq ] && touch -d @0 $d/new/tb_disp_eq     # (in a folder used before: linked again, also when only REF's side changed)
  $V $VF $G --prefix Vnew --exe --build -j ${EQ_J:-4} $EQ_VDEF -Mdir $d/new -CFLAGS "-O2 -I$(realpath $d/old)" \
     $NEW sim/ds/tb_disp_eq_top.sv $(realpath sim/ds/tb_disp_eq.cpp) $(realpath $d/old/Vold__ALL.a) \
     -o tb_disp_eq > $d/new.log 2>&1 || { grep -E "%Error|error" $d/new.log | head; exit 1; }
  for s in ${EQ_SEEDS:-1 2}; do
    out=$($d/new/tb_disp_eq --cycles ${EQ_CYCLES:-3000000} --seed $s $EQ_ARGS 2>&1 | grep -E "^disp_eq|^layer|^PASS|^FAIL|^cycle|nds_disp|gpu2d_bg LAD|gpu2d_obj (RMP|ORW|OBW)" | head -14 | tr '\n' ' ')
    echo "$cfg seed $s: $out"
    case "$out" in *PASS*) ;; *) fail=1 ;; esac
    case "$out" in *nds_disp*|*"gpu2d_bg LAD"*|*"gpu2d_obj RMP"*|*"gpu2d_obj ORW"*|*"gpu2d_obj OBW"*) fail=1 ;; esac
  done
done
exit $fail
