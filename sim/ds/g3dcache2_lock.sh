#!/bin/sh
# nds_g3d_cache2 with its tag store and RAMs in lockstep against REF's (tb_g3dcache2_lock.sv), at the texture and the
# palette cache's card settings; seeds 1-4.  g3dcache2_lock.sh BUILD_DIR REF [EXTRA_VERILATOR_ARGS] (e.g. +define+G3D_TC2_MUT)
set -e
B=$1; REF=$2; X=${3:-}; V=${VERILATOR:-$(dirname "$0")/../../tools/verilator-locked}
mkdir -p $B
{ git show $REF:rtl/gpu3d/gpu3d_ram.sv; git show $REF:rtl/ds/nds_lcache.sv
  git show $REF:rtl/ds/nds_gpu3d.sv | sed -n '/^module nds_g3d_cache2/,/^endmodule/p'; } > $B/ref0.sv
sed -n '/^module nds_g3d_cache2/,/^endmodule/p' rtl/ds/nds_gpu3d.sv > $B/new.sv
# every module of the reference renamed *_ref; its mutant switches too
sed -n 's/^module \([A-Za-z0-9_]*\).*/s|\\b\1\\b|\1_ref|g/p' $B/ref0.sv > $B/ren.sed; echo 's/_MUT$/_MUT_NOT_IN_REF/' >> $B/ren.sed
sed -f $B/ren.sed $B/ref0.sv > $B/ref.sv
fail=0
for p in "-GAW=19 -GLW=10 -GWAYS=3" "-GAW=17 -GLW=8 -GWAYS=1 -GSCAN=${PSCAN:-1}"; do
  d=$B/obj$(echo "$p" | tr -dc 'A-Z0-9'); mkdir -p $d
  $V --binary -j 4 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-MULTIDRIVEN $X $p ${QFE:+-GQFE=$QFE} \
     --top-module tb_g3dcache2_lock -Mdir $d rtl/gpu3d/gpu3d_ram.sv rtl/ds/nds_lcache.sv $B/ref.sv $B/new.sv sim/ds/tb_g3dcache2_lock.sv \
     > $d/verilator.log 2>&1 || { grep -E "%Error" $d/verilator.log | head; exit 1; }
  for s in 1 2 3 4; do
    out=$($d/Vtb_g3dcache2_lock +seed=$s +cycles=${EQ_CYCLES:-400000} $([ $s = 4 ] && echo +flush=60) 2>&1 | grep -E "^G3DC2LOCK|^PASS|^FAIL|^DIFF|rror" | tail -3 | tr '\n' ' '); echo "$out"
    case "$out" in *PASS*) ;; *) fail=1 ;; esac
  done
done
exit $fail
