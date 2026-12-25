#!/usr/bin/env bash
# The games' L + R + START + SELECT soft reset through nds_controls (tb_softreset.sv): run.sh; MUTATE_EXPR='sed expr' mutates
# a copy of nds_controls.sv, MUTATE_PAD a copy of psx_pocket_pad_combo.sv.
set -euo pipefail
cd "$(dirname "$0")/../../.."
PATH=${TOOLS:-build/tools/oss-cad-suite/bin}:$PATH
out=build/softreset; rm -rf "$out"; mkdir -p "$out"
cp rtl/pocket/nds_controls.sv rtl/pocket/psx_pocket_pad_combo.sv "$out/"
[ -n "${MUTATE_EXPR:-}" ] && { sed -i -e "$MUTATE_EXPR" "$out/nds_controls.sv"; cmp -s rtl/pocket/nds_controls.sv "$out/nds_controls.sv" && { echo "mutation did not change it"; exit 2; }; }
[ -n "${MUTATE_PAD:-}" ] && { sed -i -e "$MUTATE_PAD" "$out/psx_pocket_pad_combo.sv"; cmp -s rtl/pocket/psx_pocket_pad_combo.sv "$out/psx_pocket_pad_combo.sv" && { echo "mutation did not change it"; exit 2; }; }
verilator --binary --timing -j 8 -Wno-fatal -Wno-WIDTH -Wno-UNUSEDSIGNAL -Wno-PINMISSING --top-module tb_softreset --Mdir "$out/obj" \
    "$out/psx_pocket_pad_combo.sv" "$out/nds_controls.sv" sim/pocket/softreset/tb_softreset.sv > "$out/build.log" 2>&1 \
    || { grep -E "%Error" "$out/build.log" | head -8 | cut -c1-220; exit 1; }
"$out/obj/Vtb_softreset" | grep -E "PASS|FAIL" | head -12
