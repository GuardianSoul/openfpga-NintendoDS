#!/bin/bash
# sim/pocket_ds/hotw_eq/run.sh BUILD [CLOCKS] [SEEDS] [eq mut ring card]: nds_sdram_bus WX 10 (core_top_ds SDB_WX) against WX 0
#  eq:   two arbiters in lock step, random requests from every port, every output and pin every clk_mem (tb.sv)     mut: a planted bug each, same bench
#  ring: sim/pocket_ds/ring_wait with the ring's block read ahead and the capture first (RA, CAPF), every load: figures, takes and their clocks the same
#  card: sim/pocket_ds/hot_card, the Pocket's words and the save's reads against the urgent chain: the same
# In every run nds_sdram_bus itself compares the new flags with m_valid & ~m_take on every clock (an $error)
cd "$(dirname "$0")/../../.."; B=${1:?BUILD}; N=${2:-2000000}; S=${3:-8}; W=${4:-eq mut ring card}; mkdir -p "$B"; B=$(realpath "$B"); fail=0
V=${VERILATOR:-tools/verilator-locked}; [ -x "$V" ] || V=/home/user/Git/NDS_Pocket/tools/verilator-locked
F="--binary --timing -j 4 -O2 -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-MULTIDRIVEN"
mk() { local d=$1; shift; mkdir -p $B/$d; nice -n 10 $V $F "$@" -Mdir $B/$d > $B/$d.log 2>&1 || { grep -m8 -iE "%error|error:" $B/$d.log; echo "BUILD FAILED $d"; exit 2; }; }
M="sim/phase1/sim_prims.sv sim/phase1/sdram_chip_model.sv rtl/pocket/nds_sdram_mc.sv rtl/pocket/nds_sdram_bus.sv rtl/pocket/nds_cdc.sv"
R="nice -n 10"
case " $W " in *" eq "*)
  mk eq --top-module tb_hotw_eq $M sim/pocket_ds/hotw_eq/tb.sv
  for s in $(seq $S); do o=$($R $B/eq/Vtb_hotw_eq +seed=$s +clocks=$N 2>&1 | grep -v "^- "); echo "$o" | cut -c1-330; case "$o" in *Error*|*ERROR*) fail=1 ;; *EQUIVALENT*) ;; *) fail=1 ;; esac; done ;;
esac
case " $W " in *" mut "*)
  for m in SDBUS_WXT_MUT SDBUS_WXL_MUT SDBUS_WX3_MUT; do mk $m --top-module tb_hotw_eq +define+$m $M sim/pocket_ds/hotw_eq/tb.sv
    o=$($R $B/$m/Vtb_hotw_eq +seed=1 +clocks=$N +verilator+error+limit+1000000 2>&1 | grep -v "^- "); echo "planted $m: $(echo "$o" | grep -m1 "^first difference" | cut -c1-200) | the bus's own check: $(echo "$o" | grep -c "nds_sdram_bus WX") times"
    echo "$o" | grep -q "^first difference" && echo "$o" | grep -q "nds_sdram_bus WX" || { echo "planted $m: MISSED"; fail=1; }; done ;;      # (a run goes on past the bus's own message: the comparison must see the bug too)
esac
same() { if cmp -s $B/$1.0 $B/$1.1 && grep -q "^takes" $B/$1.1 && ! grep -q "Error\|ERROR" $B/$1.1; then echo "$1 same [$2]: $(grep ^takes $B/$1.1)"; else echo "$1 DIFFERENT [$2]"; diff $B/$1.0 $B/$1.1 | head -4 | cut -c1-240; fail=1; fi; }
case " $W " in *" ring "*)
  T="$M rtl/gpu3d/gpu3d_ram.sv rtl/ds/nds_g3d_ring.sv sim/pocket_ds/ring_wait/tb.sv"; for x in 0 1; do mk r$x --top-module tb_ring_wait -GW0=1 -GWX=$((x * 10)) -GRA=1 -GCAPF=1 $T; done
  while read -r a; do for x in 0 1; do $R $B/r$x/Vtb_ring_wait +frames=1 $a 2>&1 | grep -v "^- " > $B/ring.$x; done; same ring "$a"; done <<'L'
+rast=1538
+rast=4200 +blk=1 +vw=1 +cap=1 +capn=8
+rast=2600 +blk=1 +vw=1 +cap=1 +capn=8 +card=40 +post=12 +scat=1
+rast=2600 +blk=1 +vw=2 +cap=1 +capn=8 +card=40 +p0=64 +post=12 +scat=1
+rast=1538 +blk=3 +vw=2 +cap=1 +card=30 +p0=200 +seed=2
L
  ;;
esac
case " $W " in *" card "*)
  T="$M rtl/pocket/nds_bport_share.sv rtl/pocket/nds_save_read.sv rtl/pocket/nds_sig.sv rtl/pocket/nds_bus_tests.sv rtl/pocket/nds_apf_host.sv rtl/apf/core_bridge_cmd_lean.v rtl/apf/nds_dt_sdp.sv sim/pocket_ds/hot_card/tb.sv"
  for x in 0 1; do mk c$x --top-module tb_hot_card -GW0=1 -GWX=$((x * 10)) -GSAVE_DRY=1 $T; done
  while read -r a; do for x in 0 1; do $R $B/c$x/Vtb_hot_card $a 2>&1 | grep -v "^- " > $B/card.$x; done; same card "$a"; grep -m1 -oE "fifo max [^|]*\| save bad [^|]*\| of [0-9]+ words|WHOLE .*" $B/card.1 | cut -c1-220; done <<'L'
+job=0 +ns=1000 +lines=60 +ring=1538 +ringat=8 +vw=1 +cap=1 +capn=4 +post=9 +scat=1 +blk=1 +p0=32 +p6=32 +serv=35 +card=80 +seed=1
+job=0 +ns=1190 +lines=60 +ring=400 +ringat=11 +vw=2 +cap=1 +capn=8 +blk=12 +p0=64 +seed=2
+job=1 +ns=1000 +lines=60 +ring=1538 +ringat=8 +vw=1 +cap=1 +capn=4 +post=9 +scat=1 +blk=1 +p0=32 +p6=32 +seed=3
+job=1 +ns=1190 +lines=60 +ring=700 +ringat=14 +vw=2 +cap=0 +post=14 +blk=20 +p0=64 +p6=32 +serv=35 +card=80 +seed=4
+job=2 +ns=1190 +lines=300 +quiet=60000 +ring=1538 +ringat=8 +vw=1 +cap=1 +blk=1 +p0=32 +serv=35 +card=80 +seed=5
L
  ;;
esac
[ $fail = 0 ] && echo "hotw_eq: AS EXPECTED" || echo "hotw_eq: NOT AS EXPECTED"; exit $fail
