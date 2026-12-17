#!/usr/bin/env bash
# nds_apf_host DIAG_LOAD = 0 (the default) against REF's, every output every clock under random bridge traffic
# (tb_apf_eq.sv); DIAG_LOAD = 1 must differ (the check's mutant: the log slot's writes reach the FIFO).
#   apf_eq.sh [REF=044f83d40] [seeds=4]
set -euo pipefail
cd "$(dirname "$0")/../../.."
ref=${1:-044f83d40}; seeds=${2:-4}
out=${APF_EQ_WORK:-build/apf_eq}; rm -rf "$out"; mkdir -p "$out"
git show "$ref:rtl/pocket/nds_apf_host.sv" | sed -E 's/\bmodule nds_apf_host\b/module old_nds_apf_host/' > "$out/old.sv"
rc=0
for dl in 0 1; do
    nice -n 10 tools/verilator-locked --binary -O2 -j 4 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL --top-module tb_apf_eq \
        -GDIAG_LOAD=$dl --Mdir "$out/obj$dl" rtl/pocket/nds_sig.sv "$out/old.sv" rtl/pocket/nds_apf_host.sv sim/pocket/psb/tb_apf_eq.sv \
        > "$out/build$dl.log" 2>&1 || { grep %Error "$out/build$dl.log" | head; exit 2; }
    same=0
    for s in $(seq 1 "$seeds"); do "$out/obj$dl/Vtb_apf_eq" +seed=$s | grep -E "^ *(SAME|DIFFERENT)" | tee -a "$out/runs$dl.log" | grep -qE "^ *SAME" && same=$((same + 1)) || true; done
    if [ $dl = 0 ]; then echo "apf_eq DIAG_LOAD 0 against $(git rev-parse --short "$ref"): $same/$seeds identical"; [ $same = $seeds ] || rc=1
    else echo "apf_eq DIAG_LOAD 1 (mutant): $((seeds - same))/$seeds differ"; [ $same = 0 ] || rc=1; fi
    rm -rf "$out/obj$dl"
done
exit $rc
