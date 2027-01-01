#!/usr/bin/env bash
# nds_sdram_bport RREG 0 (SD_RLAT 8): the ROM cache's port hands on the word FIFO's registers without its own (tb.sv). The same bench with RREG 1, and a planted bug
# (the word a clock behind its valid, BPORT_RREG_MUT) that must fail.      run.sh [SEEDS=4]
set -uo pipefail; cd "$(dirname "$0")/../../.."; o=build/bport_rreg; rm -rf $o; mkdir -p $o; bad=0
for v in "1 " "0 " "0 BPORT_RREG_MUT"; do read -r r m <<< "$v"
    ${VERILATOR:-tools/verilator-locked} --binary --timing -O2 -j 4 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-MULTIDRIVEN --top-module tb -GRREG=$r ${m:+"+define+$m"} --Mdir $o/obj \
        rtl/pocket/nds_sdram_bus.sv rtl/pocket/nds_bport_share.sv $(git ls-files 'rtl/pocket/nds_cdc.sv') sim/pocket_ds/bport_rreg/tb.sv > $o/build$r$m.log 2>&1 || { grep %Error $o/build$r$m.log | head; exit 2; }
    for s in $(seq 1 ${1:-4}); do $o/obj/Vtb +seed=$s > $o/run.log 2>&1; l=$(grep -a "^PASS\|^FAIL" $o/run.log | head -1); grep -qa "ERROR" $o/run.log && k=FAIL || k=${l%% *}
        echo "  ${m:-rtl} seed $s: ${l:-no result}"; [ "$k" = "$([ -z "$m" ] && echo PASS || echo FAIL)" ] || bad=1; done
    rm -rf $o/obj
done; [ $bad = 0 ] && echo "ALL AS EXPECTED" || echo WRONG; exit $bad
