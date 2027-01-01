#!/bin/bash
# sim/ds/disp_oamdma.sh OUT [FLAGS]: OAM rewritten by an immediate DMA, 19 start clocks in the line, both engines (tb_disp_oamdma.cpp), on this tree's
# nds_disp and gpu2d; FLAGS are the version's Verilator parameters. Without a copy of OAM taken at the line's start it must FAIL (0.6.0 to
# NDSPlay112: 18 of 18 judged cases, four of them with a broken line on engine A); with one, none of the 18
set -e
cd "$(dirname "$0")/../.."; O=${1:?OUT}; shift; mkdir -p $O
nice -n 10 ${VERILATOR:-/home/user/Git/NDS_Pocket/tools/verilator-locked} --cc --exe --build -j ${J:-6} -O3 --x-assign fast --x-initial fast -Wno-fatal \
  -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-CASEINCOMPLETE --top-module tb_disp_eq_top --prefix Voam -Mdir $O +define+TB_FULL +define+TB_FF "$@" \
  -GTAG_MLAB=1 -GOAM_CPU=1 -GTEX_IDXW=7 -GHURRY_AT=1 rtl/gpu2d/gpu2d_pkg.sv rtl/ds/nds_ram.sv rtl/gpu2d/gpu2d_ram.sv \
  rtl/gpu2d/gpu2d_cache.sv rtl/gpu2d/gpu2d_bg.sv rtl/gpu2d/gpu2d_obj.sv rtl/gpu2d/gpu2d.sv rtl/ds/nds_disp_refs.sv rtl/ds/nds_disp.sv \
  sim/ds/tb_disp_eq_top.sv $(realpath sim/ds/tb_disp_oamdma.cpp) -o tb > $O.log 2>&1 || { grep -E "rror" $O.log | head; exit 1; }
nice -n 10 $O/tb
