#!/bin/bash
# sim/ds/tsp4_2d.sh BUILD [srb|spi|io|fog]: the paths of #4419 (b15), cut by switches that change no output, with a planted bug each:
#  srb: nds_top's sr_bh without the reset (TSP_2D 64) beside the old one, random swaps and resets (srb_eq.py)
#  spi: nds_spi TCQ (FAB_TM 64) against REF's nds_spi, random SPI traffic with touch conversions (spi_eq)
#  io:  nds_io A7P (FAB_TM 64) behind the fabric: every device request against io_req's, every clock, random accesses (fab_tm)
#  fog: gpu3d_fpass DTQ (G3D_TSR 4) against without: g3d_lba.sh's eight sets at 0.6.0's raster parameters, every pixel, texture and
#       palette request with its clock; its registers against the old product on every density taken
cd "$(dirname "$0")/../.."; B=${1:?BUILD}; W=${2:-srb spi io fog}; REF=${REF:-7cd92426b}; mkdir -p "$B"; B=$(realpath "$B"); fail=0
V=/home/user/Git/NDS_Pocket/tools/verilator-locked; [ -x $V ] || V=$PWD/tools/verilator-locked
say() { [ "$2" = "$3" ] && echo "ok    $1: $2" || { echo "WRONG $1: $2 (wanted $3)"; fail=1; }; }
case " $W " in *" srb "*)
  python3 sim/ds/srb_eq.py > $B/srb.sv || exit 2
  for m in "" SRB_MUT; do
    nice -n 10 $V --binary --timing -j 4 -O2 -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH ${m:++define+$m} --top-module tb_srb --Mdir $B/srb$m $B/srb.sv > $B/srb$m.log 2>&1 || { grep -m5 %Error $B/srb$m.log; exit 2; }
    r=pass; for s in 1 2 3; do o=$($B/srb$m/Vtb_srb +seed=$s | grep -v "^- "); echo "$o" | tail -1; case "$o" in *PASS*) ;; *) r=fail ;; esac; done
    [ -z "$m" ] && say "srb" $r pass || say "srb $m" $r fail
  done ;;
esac
case " $W " in *" spi "*)
  sed 's/TCQ = 1.b0/TCQ = 1'"'"'b1/' rtl/ds/nds_spi.sv > $B/nds_spi_on.sv; grep -q "TCQ = 1'b1" $B/nds_spi_on.sv || exit 2
  bash sim/ds_dev/spi_eq/spi_eq.sh $REF 5 $B/nds_spi_on.sv && r=pass || r=fail; say "spi TCQ" $r pass
  DEF=SPI_TCQ_MUT bash sim/ds_dev/spi_eq/spi_eq.sh $REF 1 $B/nds_spi_on.sv > $B/spim.txt; grep -q "^spi_eq: 0/1" $B/spim.txt && r=fail || r=pass; grep -m2 FAIL $B/spim.txt; say "spi SPI_TCQ_MUT" $r fail ;;
esac
case " $W " in *" io "*)
  TM=124 sim/ds/fab_tm/run.sh $B/io $REF && r=pass || r=fail; say "io A7P" $r pass
  ONLY=card TM=124 EQ_CYCLES=300000 sim/ds/fab_tm/run.sh $B/iom $REF "+define+IO_A7P_MUT" && r=pass || r=fail; [ -x $B/iom/card/Vtb_fab_tm ] || r="not built"; say "io IO_A7P_MUT" "$r" fail ;;
esac
case " $W " in *" fog "*)
  export VERILATOR=$V LB1=1 REAR=1 HASH=1 JOBS=${JOBS:-2}; Q="-GTXD=0 -GPXD=0 -GEQT=32 -GEQP=16 -GEQW=5 -GEQWP=5 -GNP5=1 -GTSP=1"
  one() { EXTRA="$Q -GTSR=$2" bash sim/gpu3d/g3d_lba.sh "$B/$1" "$3" > "$B/$1.txt" 2>&1; tail -2 "$B/$1.txt" | cut -c1-200; for k in 0 1 2 3 4 5 6 7; do grep -aE '^(ok|FAIL) ' "$B/$1/raw$k.txt"; done > "$B/$1.lines"; }
  one off 3 ""; one on 7 ""; one bug 7 "+define+G3D_DTQ_MUT"
  n=$(cat $B/on/raw*.txt | grep -ac DTQ); c=$(wc -l < $B/off.lines)
  [ $c -gt 1000 ] && grep -q "LBA PASS" $B/off.txt && grep -q "LBA PASS" $B/on.txt && cmp $B/off.lines $B/on.lines && [ $n = 0 ] && r=same || r=differs; say "fog DTQ, $c frames, $n assertions" $r same
  a=$(cat $B/bug/raw*.txt | grep -ac DTQ); d=$(diff $B/off.lines $B/bug.lines | grep -c '^>'); [ $a -gt 0 ] || [ $d -gt 0 ] && r=differs || r=same; [ -x $B/bug/obj/Vgpu3d_raster ] || r="not built"
  say "fog G3D_DTQ_MUT, $d frames, $a assertions" "$r" differs ;;
esac
[ $fail = 0 ] && echo "tsp4_2d: AS EXPECTED" || echo "tsp4_2d: NOT AS EXPECTED"; exit $fail
