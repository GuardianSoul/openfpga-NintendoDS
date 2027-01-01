#!/bin/bash
# a7_rot_eq.sh: arm7_ds's registered rotation (rot_q, nx_q) against the rule worked out in E, by induction over every state (yosys, SAT):
# the invariant of the registered controls and rot_is == rot_was. LAR 0 and 1; the planted bugs A7_ROT_MUT1 (the rotation stays past E's
# first cycle: LAR 1) and A7_ROT_MUT2 (RRX by 0) must fail
cd "$(dirname "$0")/../.."; D=$PWD/build/a7_rot_eq; mkdir -p "$D"; export PATH=build/tools/oss-cad-suite/bin:$PATH
F="rtl/arm/arm_pkg.sv rtl/arm/arm_thumb.sv rtl/arm/arm_mul.sv rtl/ds/nds_ram.sv rtl/gpu2d/gpu2d_ram.sv rtl/arm/arm7_ds.sv"
one() { local n=$1 lar=$2; shift 2; { echo "plugin -i slang
read_slang --allow-use-before-declare -D SYNTHESIS -D ALTERA_RESERVED_QIS -D A7_ROTCHK -D A7_ROT_FORMAL $* --top arm7_ds -G TMX=1 -G RHW=1 -G MULH=1 -G LAR=$lar $F
hierarchy -top arm7_ds
proc
flatten
opt -full
memory_map
async2sync
chformal -lower
opt -full
select -assert-min 1 t:\$assert
sat -tempinduct -prove-asserts -set-init-zero -seq 1 -maxsteps 3 -verify"; } > "$D/$n.ys"
  nice -n 10 timeout 300 yosys -Q -l "$D/$n.log" "$D/$n.ys" > /dev/null 2>&1; echo "$n rc $? $(grep -a 'Induction step proven\|proof did fail\|ERROR\|Reached maximum\|SUCCESS' "$D/$n.log" | tail -n 1 | cut -c1-140)"; }
one new1 1 & one new0 0 & one mut1 1 -D A7_ROT_MUT1 & one mut2 1 -D A7_ROT_MUT2 & wait
