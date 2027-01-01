#!/usr/bin/env bash
# tb_blow.sv against REF (default c9fb5b712, before Blow), idle and blowing on and off, then planted bugs it must catch
set -euo pipefail
cd "$(dirname "$0")/../../.."
PATH=${TOOLS:-build/tools/oss-cad-suite/bin}:$PATH
out=build/blow; mkdir -p $out; S=rtl/ds/nds_spi.sv
git show "${1:-c9fb5b712}:$S" | sed 's/^module nds_spi\b/module nds_spi_ref/' > $out/ref.sv
build() { tools/verilator-locked --binary --timing -j 6 -O2 -Wno-fatal -Wno-lint -Wno-style -GSEED="${SEED:-1}" --top-module tb_blow --Mdir $out/$1 "$2" $out/ref.sv rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv \
        sim/ds_dev/spi_eq/tb_blow.sv > $out/build.log 2>&1 || { tail -20 $out/build.log; exit 1; }; }
build good $S
r=$($out/good/Vtb_blow +dump=$out/samples | grep -v '^- '); echo "$r"; grep -q 'BLOW PASS' <<< "$r"
r=$($out/good/Vtb_blow +blow | grep -v '^- \|^  '); echo "$r"; grep -q 'BLOW PASS' <<< "$r"; rm -rf $out/good
mut() { # name, old, new
    python3 - "$S" $out/mut.sv "$2" "$3" <<'P'
import sys
s = open(sys.argv[1]).read(); assert s.count(sys.argv[3]) == 1, sys.argv[3]; open(sys.argv[2], 'w').write(s.replace(sys.argv[3], sys.argv[4]))
P
    build $1 $out/mut.sv; r=$($out/$1/Vtb_blow | grep -v '^- ' || true); rm -rf "${out:?}/$1"
    if grep -q 'BLOW FAIL' <<< "$r"; then echo "caught: $1  [$(grep -m1 'ERROR\|  ' <<< "$r")]"; else echo "MISSED: $1"; exit 1; fi; }
mut idle_not_silent "n[3:0]} : 12'h800;" "n[3:0]} : 12'h810;"
mut other_channel "3'd6:    t_res = m_res;" "3'd6, 3'd3:    t_res = m_res;"
mut no_alternation "if (tc_go && v[6:4] == 3'd6) alt <= !alt;" ""
mut alt_below_8_bits "n[7:5], alt, n[3:0]" "n[7:4], n[3:1], alt"
mut side_every_line "line && n[3:0] == 4'd0" "line"
mut side_stuck "side <= !side" "side <= side"
