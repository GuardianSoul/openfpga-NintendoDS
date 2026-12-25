#!/usr/bin/env bash
# Back end B: nds_gba_cart behind nds_gbaslot (CART) on its pin-model bench (tb_gbacart.sv), each slot content
# (a GBA cartridge, a GB cartridge, nothing, a GBA cartridge with a bad header byte 0xB2, one with a flash chip, a GBA cartridge powered late), then each planted mutant must fail.
#   gba_cart.sh [seeds] [ops]
set -euo pipefail
cd "$(dirname "$0")/../../.."
PATH=${TOOLS:-build/tools/oss-cad-suite/bin}:$PATH
seeds=${1:-4}; ops=${2:-300}
out=build/gba_cart; rm -rf "$out"; mkdir -p "$out"
build() {   # build DIR [define]
    verilator --binary --timing -O2 -j 8 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL ${2:+-D$2} \
        --top-module tb_gbacart --Mdir "$out/$1" rtl/ds/nds_gbaslot.sv rtl/pocket/nds_gba_cart.sv sim/ds/gba_slot/tb_gbacart.sv \
        > "$out/$1.log" 2>&1 || { grep -E "%Error" "$out/$1.log" | head; exit 1; }
}
run() {     # run DIR -> passing runs of (modes x seeds)
    local pass=0
    for m in gba gb empty emptylo badsig late flash; do for s in $(seq 1 "$seeds"); do
        "$out/$1/Vtb_gbacart" +mode=$m +seed=$s +ops=$ops | grep -E "^(PASS|FAIL)" | tail -1 | tee -a "$out/$1.runs" | grep -q '^PASS' && pass=$((pass + 1)) || true
    done; done
    echo $pass
}
n=$((7 * seeds))
build base; p=$(run base); echo "gba_cart: $p/$n PASS"; grep -m4 "^PASS" "$out/base.runs" | awk '!seen[$2]++'
[ "$p" = "$n" ] || { grep -m3 FAIL "$out/base.runs"; exit 1; }
for m in GC_GB_MUT GC_SIG_MUT GC_HW_MUT GC_RETRY_MUT GC_HOLD_MUT GC_XLATE_MUT GC_CS2_MUT GC_P30_MUT; do
    build $m $m; p=$(run $m)
    if [ "$p" -lt "$n" ]; then echo "$m: caught ($(grep -m1 FAIL "$out/$m.runs"))"; else echo "$m: NOT caught"; exit 1; fi
done
