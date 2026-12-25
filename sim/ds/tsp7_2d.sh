#!/bin/bash
# sim/ds/tsp7_2d.sh BUILD: nds_sram HNQ (FAB_TM 256) beside one without it, on the chip model: every pin, the data out, done and the read words, every
# clock (sim/pocket_ds/tb_sram.sv HN), with and without AFREE, chips of two speeds; a planted bug (the low half's enables), which must be caught
cd "$(dirname "$0")/../.."; B=${1:?BUILD}; mkdir -p "$B"; B=$(realpath "$B"); fail=0; V=/home/user/Git/NDS_Pocket/tools/verilator-locked; [ -x $V ] || V=$PWD/tools/verilator-locked
for c in "1 1 3 -" "1 1 2 -" "0 1 3 -" "1 0 3 -" "1 1 3 SRAM_HNQ_MUT"; do set -- $c; d=$B/s$1$2$3$4; m=${4#-}
  nice -n 10 $V --binary --timing -j 4 -O2 -Wno-fatal -Wno-lint -Wno-style ${m:++define+$m} -GAF="1'b$1" -GHN="1'b$2" -GST=$3 --top-module tb_sram --Mdir $d rtl/pocket/nds_sram.sv sim/pocket_ds/tb_sram.sv > $d.log 2>&1 || { grep -m5 %Error $d.log; exit 2; }
  o=$($d/Vtb_sram 2>&1); echo "$o" | grep tb_sram; echo "$o" | grep -q ", 0 errors" && ! echo "$o" | grep -q "rror:" && r=pass || r=caught
  w=$([ -z "$m" ] && echo pass || echo caught); [ $r = $w ] && echo "ok    AFREE $1 HNQ $2, chip $3 $m: $r" || { echo "WRONG AFREE $1 HNQ $2, chip $3 $m: $r"; echo "$o" | head -3; fail=1; }
done
[ $fail = 0 ] && echo "tsp7_2d: AS EXPECTED" || echo "tsp7_2d: NOT AS EXPECTED"; exit $fail
