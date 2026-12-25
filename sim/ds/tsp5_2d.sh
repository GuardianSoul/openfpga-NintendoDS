#!/bin/bash
# sim/ds/tsp5_2d.sh BUILD [fab|sram|disp|sdc]: the paths of #4422 (b15), cut by switches that change no output, with a planted bug each:
#  fab:  nds_fabric UGA (FAB_TM 128): every output and the copy queue against REF's, every clock, random accesses (fab_tm)
#  sram: nds_sram AFREE (FAB_TM 128): the chip model, and beside one without it (tb_sram AF)
#  disp: nds_disp PRQ (TSP_2D 128): every output against REF's, every clock (disp_eq), three parameter sets, two seeds
#  sdc:  two clocks from the fabric's request to nds_l3d_xscroll's register: formal (fab2clk)
cd "$(dirname "$0")/../.."; B=${1:?BUILD}; W=${2:-fab sram disp sdc}; REF=${REF:-5ebf1b15b}; mkdir -p "$B"; B=$(realpath "$B"); fail=0
V=/home/user/Git/NDS_Pocket/tools/verilator-locked; [ -x $V ] || V=$PWD/tools/verilator-locked
say() { [ "$2" = "$3" ] && echo "ok    $1: $2" || { echo "WRONG $1: $2 (wanted $3)"; fail=1; }; }
case " $W " in *" fab "*)
  TM=252 sim/ds/fab_tm/run.sh $B/fab $REF && r=pass || r=fail; say "fab UGA" $r pass
  ONLY=iof5 TM=252 EQ_CYCLES=300000 sim/ds/fab_tm/run.sh $B/fabm $REF "+define+FAB_UGA_MUT" && r=pass || r=fail; [ -x $B/fabm/iof5/Vtb_fab_tm ] || r="not built"; say "fab FAB_UGA_MUT" "$r" fail ;;
esac
case " $W " in *" sram "*)
  for c in "0 3 -" "1 3 -" "1 2 -" "1 3 SRAM_AFREE_MUT"; do set -- $c; d=$B/sram$1$2$3; m=${3#-}
    nice -n 10 $V --binary --timing -j 4 -O2 -Wno-fatal -Wno-lint -Wno-style ${m:++define+$m} -GAF="1'b$1" -GST=$2 --top-module tb_sram --Mdir $d rtl/pocket/nds_sram.sv sim/pocket_ds/tb_sram.sv > $d.log 2>&1 || { grep -m5 %Error $d.log; exit 2; }
    o=$($d/Vtb_sram); echo "$o" | grep tb_sram; echo "$o" | grep -q ", 0 errors" && ! echo "$o" | grep -q "rror:" && r=pass || r=fail
    say "sram AFREE $1, chip $2 $m" $r $([ -z "$m" ] && echo pass || echo fail)
  done ;;
esac
case " $W " in *" disp "*)
  EQ_VDEF=+define+TB_PRQ sh sim/ds/disp_eq.sh $V $B/disp $REF && r=pass || r=fail; say "disp PRQ" $r pass
  EQ_CFGS=rel EQ_SEEDS=1 EQ_VDEF="+define+TB_PRQ +define+DISP_PRQ_MUT" sh sim/ds/disp_eq.sh $V $B/dispm $REF && r=pass || r=fail; [ -x $B/dispm/rel/new/tb_disp_eq ] || r="not built"; say "disp DISP_PRQ_MUT" "$r" fail ;;
esac
case " $W " in *" sdc "*) sim/ds/fab2clk/run.sh && r=proven || r=fail; say "sdc xscroll" $r proven ;; esac
[ $fail = 0 ] && echo "tsp5_2d: AS EXPECTED" || echo "tsp5_2d: NOT AS EXPECTED"; exit $fail
