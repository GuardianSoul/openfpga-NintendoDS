#!/usr/bin/env bash
# nds_apf_host MS_W 16 (GL_CUT 32768) against REF's host with 32-bit counters, the card's parameters: tb.sv. SAME for every seed; the planted bug (one bit too few
# for a millisecond's clocks, APF_MSW_MUT) must differ.      run.sh [REF=3fea37ff3] [SEEDS=4]
set -uo pipefail; cd "$(dirname "$0")/../../.."; ref=${1:-3fea37ff3}; seeds=${2:-4}; o=build/apf_msw; rm -rf $o; mkdir -p $o; bad=0
p() { sed -nE "s/^ *parameter +(integer|bit|)? *(\[[^]]*\])? *$1 *= *([^,/ ]+).*/\3/p" rtl/pocket/core_top_ds.sv | head -1; }
G="-GLINK_FIX=$(p LINK_FIX) -GSAVE_DRY=$(p SAVE_DRY)"; [ "$(p GBA_SLOT)" = 0 ] || G="$G -GGBA_ID=13"; echo "the card's: $G"
git show "$ref:rtl/pocket/nds_apf_host.sv" | sed -E 's/\bmodule nds_apf_host\b/module old_nds_apf_host/' > $o/old.sv
for m in "" APF_MSW_MUT; do for c in 7 74; do
    [ -z "$m" ] || [ $c = 74 ] || continue
    ${VERILATOR:-tools/verilator-locked} --binary -O3 -j 4 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL --top-module tb $G -GMSC=$c ${m:+"+define+$m"} --Mdir $o/obj$c$m \
        rtl/pocket/nds_sig.sv $o/old.sv rtl/pocket/nds_apf_host.sv sim/pocket/apf_msw/tb.sv > $o/build$c$m.log 2>&1 || { grep %Error $o/build$c$m.log | head; exit 2; }
    s=0; for i in $(seq 1 $seeds); do $o/obj$c$m/Vtb +seed=$i 2>&1 | tee $o/run$c$m.$i.log | grep -a "SAME\|DIFFERENT" | sed "s/^ */  /"; grep -qa "^ *SAME" $o/run$c$m.$i.log && ! grep -qa "Error" $o/run$c$m.$i.log && s=$((s + 1)); done
    if [ -z "$m" ]; then echo "a millisecond of $c clocks: $s of $seeds the same"; [ $s = $seeds ] || bad=1; else echo "planted bug $m: $((seeds - s)) of $seeds differ"; [ $s = 0 ] || bad=1; fi
    rm -rf $o/obj$c$m
done; done; [ $bad = 0 ] && echo "ALL AS EXPECTED" || echo WRONG; exit $bad
