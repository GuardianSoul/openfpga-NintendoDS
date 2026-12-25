#!/usr/bin/env bash
# Build tb_geom at the card's geometry parameters (as sim/gpu3d/a123_eq/build.sh) with u_eng in lockstep against
# ENG_BASE's gpu3d_gxeng (lock.svh here).
# The card's own profile (CMX: the up3mc image, RF_PUMP and RF_W2) is not this script's: build it with
# -GRF_PUMP=1 -GRF_W2=1 -CFLAGS -DGEOM_RF_PUMP and build/geom/ucode.h (docs/results/gx-room-20261219); lock.svh
# passes RF_W2 and PU_CM to the base engine, so it runs the same image.
#   ENG_BASE=<commit> GEOM_BUILD=build/geom-x sim/gpu3d/eng_eq/build.sh [EXTRA_VERILATOR_ARGS...]
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd); cd "$root"
b=${GEOM_BUILD:-build/geom-engeq}; mkdir -p "$b/engref"
git show "${ENG_BASE:?ENG_BASE}:rtl/gpu3d/gpu3d_gxeng.sv" | sed 's/^module gpu3d_gxeng #/module gpu3d_gxeng_r0 #/' > "$b/engref/gpu3d_gxeng_r0.sv"
# the card's engine (core_top_ds GX_*, 2026-12-16): GX_PAR 3 with FU_ZSH, FU_BG, MS and SPLIT, no spill, 1,024 entries (but RF_PUMP 0: tb_geom reads the two-copy register file)
[ -f build/geom/ucode_up3m.h ] || python3 tools/gxasm/ucode.py > /dev/null
cp build/geom/ucode_up3m.h "$b/ucode.h"
make GEOM_BUILD=$b GEOM_DSCLIP=${GEOM_DSCLIP:-1} GEOM_MELON=${GEOM_MELON:-/home/user/Git/NDS_Pocket/build/census-melonds} \
  GEOM_FF=1 GEOM_LUNIT=1 GEOM_VFIN=2 GEOM_USORT=1 GEOM_PAR=3 GEOM_SPILL=0 \
  GEOM_G="-GEAW=10 -GDIV_P2X=0 -GFF_VTX=1 -GFF_TC1=1 -GFU_ZSH=1 -GFU_BG=1 -GMS=1 -GSPLIT=1 -DGX_A123_EQ -I$root/sim/gpu3d/eng_eq $root/$b/engref/gpu3d_gxeng_r0.sv $*" \
  "$b/obj-lu-vf2-ff-par3/Vgpu3d_geom"
