#!/bin/bash
# a7_shc_eq.sh [REF]: arm7_ds with the release's parameters and TMX 1, against REF's (default claude/rel060-b13; yosys: every register and output,
# by induction): the rotated immediate's carry from the rotator (#4403 ins -> shc). The planted bug A7_SHC_MUT must differ
cd "$(dirname "$0")/../.."; R=${1:-claude/rel060-b13}; D=$PWD/build/a7_shc_eq; mkdir -p "$D"; export PATH=build/tools/oss-cad-suite/bin:$PATH
git show "$R:rtl/arm/arm7_ds.sv" > "$D/old.sv" || exit 1; cp rtl/arm/arm7_ds.sv "$D/new.sv"; { echo '`define A7_SHC_MUT'; cat rtl/arm/arm7_ds.sv; } > "$D/mut.sv"
bad=0; F="$PWD/rtl/arm/arm_pkg.sv $PWD/rtl/arm/arm_thumb.sv $PWD/rtl/arm/arm_mul.sv $PWD/rtl/ds/nds_ram.sv $PWD/rtl/gpu2d/gpu2d_ram.sv"
rd() { echo "read_slang --allow-use-before-declare -D SYNTHESIS -D ALTERA_RESERVED_QIS --top arm7_ds -G TMX=1 -G RHW=1 -G MULH=${MULH:-1} $F $D/$1.sv
hierarchy -top arm7_ds
proc
flatten
opt -full
memory_dff
memory_collect
opt_clean
rename arm7_ds $2
design -stash $2"; }
for k in new mut; do
  { echo 'plugin -i slang'; rd old a; rd $k b; echo "design -copy-from a -as gold a
design -copy-from b -as gate b
async2sync
opt -full gold
opt -full gate
equiv_make gold gate eq
hierarchy -top eq
cutpoint eq/t:\$mem_v2
equiv_simple
equiv_induct -seq 2
equiv_status -assert"; } > "$D/$k.ys"
  nice -n 10 yosys -Q -l "$D/$k.log" "$D/$k.ys" > /dev/null 2>&1; r=$?
  grep -q "Executing EQUIV_STATUS pass" "$D/$k.log" || { echo "$k: not run"; tail -3 "$D/$k.log"; bad=1; continue; }
  if [ $k = new ]; then [ $r = 0 ] && grep -q "Equivalence successfully proven" "$D/$k.log" && echo "TMX 1: equal to $R" || { echo "TMX 1: DIFFERS"; bad=1; }
  else [ $r != 0 ] && echo "planted bug: differs, as it must" || { echo "planted bug: MISSED"; bad=1; }; fi
  grep "Of those cells" "$D/$k.log" | tail -1; grep -m3 "Unproven" "$D/$k.log"
done; exit $bad
