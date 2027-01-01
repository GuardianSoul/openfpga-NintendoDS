#!/bin/bash
# chan.sh [MISTER_DIR]: sys_dma alone (chan.sv), CLR 0 and 1, a planted bug, and, given a folder with NDS_MiSTer's sys_dma.sv, sys_ram.sv and nds_dsp_add2.sv, that engine
cd "$(dirname "$0")/../../.."; O=build/dma-chan; mkdir -p $O
R="rtl/sys/sys_ram.sv rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv rtl/sys/sys_dma.sv"
one() { local t=$1; shift; rm -rf $O/$t; nice -n 10 tools/verilator-locked --binary --timing -j 4 -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-MULTIDRIVEN --top-module tb_chan --Mdir $O/$t "$@" sim/ds/dma_engine/chan.sv > $O/$t.log 2>&1 || { echo "== $t: build failed"; grep -m5 Error $O/$t.log; return; }
  echo "== $t"; nice -n 10 $O/$t/Vtb_chan | grep -E 'GAP|ORDER|CLEAR|FULL|STOP|DONE|rror'; rm -rf $O/$t; }
D=""; grep -q 'bit CLR' rtl/sys/sys_dma.sv && D=+define+HAS_CLR
one ours $D $R
if [ -n "$D" ]; then one clr $D -GCLR=1 $R; one clr_mut $D +define+DMA_CLR_MUT -GCLR=1 $R; fi
[ -n "${1:-}" ] && one mister +define+MISTER $1/sys_ram.sv $1/nds_dsp_add2.sv $1/sys_dma.sv
true
