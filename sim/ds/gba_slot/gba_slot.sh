#!/usr/bin/env bash
# nds_gbaslot (rtl/ds/nds_gbaslot.sv) on its own bench (tb_gbaslot.sv), then each planted mutant must fail it.
#   gba_slot.sh [seeds] [ops]
set -euo pipefail
cd "$(dirname "$0")/../../.."
PATH=${TOOLS:-build/tools/oss-cad-suite/bin}:$PATH
seeds=${1:-8}; ops=${2:-600}
out=build/gba_slot; rm -rf "$out"; mkdir -p "$out"
build() {   # build DIR [define]
    verilator --binary --timing -O2 -j 8 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL ${2:+-D$2} \
        --top-module tb_gbaslot --Mdir "$out/$1" rtl/ds/nds_gbaslot.sv sim/ds/gba_slot/tb_gbaslot.sv > "$out/$1.log" 2>&1 \
        || { grep -E "%Error" "$out/$1.log" | head; exit 1; }
}
run() {     # run DIR -> number of passing seeds
    local pass=0
    for s in $(seq 1 "$seeds"); do
        "$out/$1/Vtb_gbaslot" +seed=$s +ops=$ops | grep -E "^(PASS|FAIL)" | tail -1 | tee -a "$out/$1.runs" | grep -q '^PASS' && pass=$((pass + 1)) || true
    done
    echo $pass
}
[ -n "${ONLY:-}" ] && { build base; "$out/base/Vtb_gbaslot" +seed=$ONLY +ops=$ops; exit; }
build base; p=$(run base); echo "gba_slot: $p/$seeds PASS"; tail -1 "$out/base.runs"
[ "$p" = "$seeds" ] || exit 1
for m in GBA_WAIT_MUT GBA_ID_MUT GBA_ERASE_MUT; do
    build $m $m; p=$(run $m)
    if [ "$p" = 0 ]; then echo "$m: caught ($(grep -m1 FAIL "$out/$m.runs"))"; else echo "$m: NOT caught ($p/$seeds pass)"; exit 1; fi
done
