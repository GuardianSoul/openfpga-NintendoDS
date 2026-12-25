#!/bin/bash
# sim/ds/tsp6_2d.sh BUILD: gpu2d_obj OMQ (TSP_2D 256; #4421's o_k -> o_ry / o_rx) against without it: tb_gpu2d's scenes with and without
# VRAM jitter, every pixel and captured halfword with its clock (sim/gpu2d/g2d_card.sh); each product against the parameter's own, every
# affine OBJ ($error). Planted bug: a turned OBJ steps by B where it should by A
cd "$(dirname "$0")/../.."; B=${1:?BUILD}; mkdir -p "$B"; B=$(realpath "$B"); T=$PWD; fail=0; export TMPDIR=$B/tmp; mkdir -p $TMPDIR   # (/tmp is shared and small)
say() { [ "$2" = "$3" ] && echo "ok    $1: $2" || { echo "WRONG $1: $2 (wanted $3)"; fail=1; }; }
export V=$T/tools/verilator-locked; [ -x $V ] || V=/home/user/Git/NDS_Pocket/tools/verilator-locked; export VERILATOR=${VERILATOR:-$V} J=4 G2D_DUMPS=${G2D_DUMPS:- }
sim/gpu2d/g2d_card.sh $T $T $B/omq "-GOMQ=1 --assert" && r=same || r=differs; say "obj OMQ" $r same
[ -x $B/omq/new/obj/Vgpu2d ] && n=$($B/omq/new/obj/Vgpu2d --scenes 2>&1 | grep -c "gpu2d_obj OMQ") || n=${n:-"not built"}; say "obj OMQ, products unlike the parameter's" "$n" 0
OB=$B/omq/old FIRST=1 sim/gpu2d/g2d_card.sh $T $T $B/omqm "-GOMQ=1 +define+G2D_OMQ_MUT" && r=same || r=differs
[ -x $B/omq/old/obj/Vgpu2d ] && [ -x $B/omqm/new/obj/Vgpu2d ] || r="not built"; say "obj G2D_OMQ_MUT" "$r" differs
[ $fail = 0 ] && echo "tsp6_2d: AS EXPECTED" || echo "tsp6_2d: NOT AS EXPECTED"; exit $fail
