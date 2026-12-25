#!/usr/bin/env bash
# psx_pocket_pad's dpad_pass, off against REF and on against a model (tb_pad_dpass.sv), then planted bugs: dpass.sh [REF=d502a46d0]
set -euo pipefail
cd "$(dirname "$0")/../../.."; PATH=${TOOLS:-build/tools/oss-cad-suite/bin}:$PATH
F=rtl/pocket/psx_pocket_pad_combo.sv; out=build/pad_dpass; rm -rf "$out"
one() { local o=$out/$1; mkdir -p "$o"; git show "${ref}:$F" | sed 's/^module psx_pocket_pad\b/module psx_pocket_pad_ref/' > "$o/ref.sv"; sed -e "$2" $F > "$o/new.sv"
  [ -z "$2" ] || ! cmp -s $F "$o/new.sv" || { echo "mutation $1 did not change it"; exit 2; }
  verilator --binary --timing -j 4 -Wno-fatal -Wno-WIDTH -Wno-UNUSEDSIGNAL -Wno-PINMISSING --top-module tb_pad_dpass --Mdir "$o/obj" "$o/new.sv" "$o/ref.sv" sim/pocket/pad_eq/tb_pad_dpass.sv > "$o/build.log" 2>&1 || { grep %Error "$o/build.log" | head -5; exit 2; }
  "$o/obj/Vtb_pad_dpass" | grep -E "PASS|FAIL|^frame" | tail -${3:-1} | cut -c1-230; }
ref=${1:-d502a46d0}
one plain "" 6
for m in "walking:s/&~dpad_d)/)/" "after_combo:s/dpad_go&!combo)/dpad_go)/" "same_frame:s/passed<=dpad_go/passed<=0/" "over_combo:s/&!combo_key;  /;  /" "ignores_off:s/dpad_go=dpad_pass&/dpad_go=/"; do printf 'planted %s: ' "${m%%:*}"; one "${m%%:*}" "${m#*:}"; done
rm -rf "$out"
