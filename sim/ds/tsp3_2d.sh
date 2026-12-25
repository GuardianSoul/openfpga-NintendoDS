#!/bin/bash
# sim/ds/tsp3_2d.sh BUILD [bg|fab|arm]: the paths of #4413 (b14), cut by switches that change no output, against the source without
# them, with planted bugs:
#  bg:  gpu2d_bg CBQ (TSP_2D 32), tb_gpu2d's scenes with every capture source, mode and factor: every pixel and captured halfword
#       with its clock (sim/gpu2d/g2d_card.sh). Mutants: a transparent source A blended; the sum not clamped
#  fab: nds_fabric FQ3 (FAB_TM 32) with FAB_TM 4-16, against REF's nds_fabric, every output every clock on random inputs (sim/ds/fab_tm).
#       Mutants: a unit's hit in any of the four lines; the 3D registers' request in any region
#  arm: arm9_mem's b_gx against its bus address, every request of random stores around the geometry ports. Mutant: the page not looked at
cd "$(dirname "$0")/../.."; B=${1:?BUILD}; W=${2:-bg fab arm}; REF=${REF:-84dede718}; mkdir -p "$B"; B=$(realpath "$B"); T=$PWD; fail=0
say() { [ "$2" = "$3" ] && echo "ok    $1: $2" || { echo "WRONG $1: $2 (wanted $3)"; fail=1; }; }
case " $W " in *" bg "*)
  export V=$T/tools/verilator-locked; [ -x $V ] || V=/home/user/Git/NDS_Pocket/tools/verilator-locked; export VERILATOR=${VERILATOR:-$V} J=4 G2D_DUMPS=" "
  sim/gpu2d/g2d_card.sh $T $T $B/bg "-GCBQ=1 --assert" && r=same || r=differs; say "bg CBQ" $r same
  for m in G2D_CBQ_MUT G2D_CBQS_MUT; do
    OB=$B/bg/old FIRST=1 sim/gpu2d/g2d_card.sh $T $T $B/bg$m "-GCBQ=1 +define+$m" && r=same || r=differs
    [ -x $B/bg/old/obj/Vgpu2d ] && [ -x $B/bg$m/new/obj/Vgpu2d ] || r="not built"; say "bg $m" "$r" differs
  done ;;
esac
case " $W " in *" fab "*)
  TM=60 sim/ds/fab_tm/run.sh $B/fab $REF && r=same || r=differs; say "fab FQ3" $r same
  for m in FAB_FQ3_MUT FAB_FQCR_MUT; do
    ONLY=card TM=60 EQ_CYCLES=300000 sim/ds/fab_tm/run.sh $B/fab$m $REF "+define+$m" && r=same || r=differs
    [ -x $B/fab$m/card/Vtb_fab_tm ] || r="not built"; say "fab $m" "$r" differs
  done ;;
esac
case " $W " in *" arm "*)
  P=sim/arm/tools; C="-GA9_CUT=15 -GA7_MULH=1 -GCPU_TM=255"; O=build/cyc_lockstep
  python3 $P/cyc_lockstep.py build t3_on work lsq $C && python3 $P/cyc_lockstep.py build t3_mut work lsq $C +define+ARM9_BGX_MUT || { echo "arm: not built"; exit 2; }
  GEN=gxport bash $P/ldwb_test.sh $O/t3_on/obj/Vtb_arm $O/t3_on/obj/Vtb_arm 20 && r=pass || r=fail; say "arm b_gx" $r pass
  $O/t3_on/obj/Vtb_arm +img0=build/gxport/1.hex +pc0=02000000 +run=1 +gxcount 2>&1 | grep "^arm9_mem"
  GEN=gxport bash $P/ldwb_test.sh $O/t3_on/obj/Vtb_arm $O/t3_mut/obj/Vtb_arm 20 && r=pass || r=fail; say "arm ARM9_BGX_MUT" $r fail ;;
esac
[ $fail = 0 ] && echo "tsp3_2d: AS EXPECTED" || echo "tsp3_2d: NOT AS EXPECTED"; exit $fail
