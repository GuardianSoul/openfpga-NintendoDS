#!/bin/bash
# sim/ds/tsp2_2d/run.sh BUILD [ring|bus|bg]: TSP_2D bits 2-4 (timing only) against the source without them, a planted bug each
#  ring: nds_g3d_ring NDQ, the old ring beside it on the same inputs, every output every clock; at the card's settings, with LLR, NX2, RING3
#  bus:  nds_sdram_bus W0, the flag against the old one every clk_mem (the bus's own check), the run's takes and figures the same
#  bg:   gpu2d_bg PFN, tb_gpu2d's scenes: every pixel and its clock (sim/gpu2d/g2d_card.sh), the count against the sum every clock
cd "$(dirname "$0")/../../.."; B=${1:?BUILD}; W=${2:-ring bus bg}; mkdir -p "$B"; B=$(realpath "$B"); V=tools/verilator-locked; fail=0
[ -x $V ] || V=/home/user/Git/NDS_Pocket/tools/verilator-locked
F="--binary --timing -j 4 -O2 -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-MULTIDRIVEN -Wno-BLKANDNBLK"
mk() { local d=$1; shift; mkdir -p $B/$d; nice -n 10 $V $F "$@" -Mdir $B/$d > $B/$d.log 2>&1 || { grep -m8 -iE "%error" $B/$d.log; exit 2; }; }
case " $W " in *" ring "*)
  R="rtl/gpu3d/gpu3d_ram.sv rtl/ds/nds_g3d_ring.sv sim/ds/tb_g3d_ring.sv"; C="--top-module tb_g3d_ring -GNDQ=1 -GYLAG=2 -GRPRI=1 -GWYLD=1 -GFENCE=1 -GCS=1 -GLEAD=192 -GRH_AT=2800"
  mk card $C $R; mk llr $C -GLLR=1 $R; mk nx2 $C -GNX2=1 $R; mk r3 $C -GRING3=1 $R; mk m1 $C +define+RING_NDQ_MUT $R; mk m2 $C +define+RING_SRI_MUT $R
  for d in card llr nx2 r3 m1 m2; do for a in "" "+busy=1 +wlag=60" "+busy=1 +wlag=60 +heavy=4 +slow=150 +skip=5"; do for s in 1 2; do
    o=$(nice -n 10 $B/$d/Vtb_g3d_ring +seed=$s +frames=10 +wack0=1 $a 2>&1 | grep -E "Error|^beside|^PASS|^FAIL" | head -3 | cut -c1-200 | tr '\n' ' '); echo "ring $d [$a] seed $s: $o"
    case "$d" in m*) case "$o" in *"Error"*|*"FAIL"*) echo x >> $B/caught-$d ;; *": 0 clocks differ"*) ;; *) echo x >> $B/caught-$d ;; esac ;; *) case "$o" in *Error*|*FAIL*) fail=1 ;; *": 0 clocks differ"*PASS*|*PASS*": 0 clocks differ"*) ;; *) fail=1 ;; esac ;; esac
  done; done; done
  for m in m1 m2; do [ -s $B/caught-$m ] && echo "ring $m: caught" || { echo "ring $m: MISSED"; fail=1; }; done ;;
esac
case " $W " in *" bus "*)
  R="sim/phase1/sim_prims.sv sim/phase1/sdram_chip_model.sv rtl/pocket/nds_sdram_mc.sv rtl/pocket/nds_sdram_bus.sv rtl/pocket/nds_cdc.sv rtl/gpu3d/gpu3d_ram.sv rtl/ds/nds_g3d_ring.sv sim/ds/tsp2_2d/tb_bus.sv"
  mk b0 --top-module tb_ring_wait $R; mk b1 --top-module tb_ring_wait -GW0=1 $R; mk bm --top-module tb_ring_wait -GW0=1 +define+SDBUS_W0_MUT $R
  while read -r a; do for d in b0 b1; do nice -n 10 $B/$d/Vtb_ring_wait +frames=1 $a 2>&1 | grep -v "^- " > $B/$d.txt; done
    if cmp -s $B/b0.txt $B/b1.txt && grep -q "^takes" $B/b1.txt && ! grep -q "Error\|ERROR" $B/b1.txt; then echo "bus same [$a]: $(grep ^takes $B/b1.txt)"; else echo "bus DIFF [$a]"; diff $B/b0.txt $B/b1.txt | head -4 | cut -c1-200; fail=1; fi
  done <<'L'
+rast=4200 +p0=64
+rast=2600 +blk=1 +vw=1 +cap=1 +card=40 +p0=64
+rast=2600 +blk=1 +vw=2 +cap=1 +card=40 +p0=64 +post=12 +scat=1
+rast=1538 +blk=3 +vw=1 +cap=1 +card=60 +p0=200 +seed=2
L
  if nice -n 10 $B/bm/Vtb_ring_wait +frames=1 +rast=4200 +p0=64 2>&1 | grep -q "nds_sdram_bus W0: port 0"; then echo "bus mutant: caught"; else echo "bus mutant: MISSED"; fail=1; fi ;;
esac
case " $W " in *" bg "*)
  T=$PWD
  G2D_DUMPS=" " J=4 sim/gpu2d/g2d_card.sh $T $T $B/bg "-GPFN=1" || fail=1
  if G2D_DUMPS=" " J=4 OB=$B/bg/old FIRST=1 sim/gpu2d/g2d_card.sh $T $T $B/bgm "-GPFN=1 +define+G2D_PFN_MUT"; then echo "bg mutant: MISSED"; fail=1
  elif [ -x $B/bg/old/obj/Vgpu2d ] && [ -x $B/bgm/new/obj/Vgpu2d ]; then echo "bg mutant: caught"; else echo "bg: not built"; fail=1; fi ;;
esac
[ $fail = 0 ] && echo "tsp2_2d: AS EXPECTED" || echo "tsp2_2d: NOT AS EXPECTED"; exit $fail
