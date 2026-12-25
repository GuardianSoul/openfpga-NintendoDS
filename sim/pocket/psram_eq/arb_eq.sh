#!/usr/bin/env bash
# nds_mr_arb with its options off against REF's, every output for every input and state reached (Yosys, induction).
#   arb_eq.sh [REF=dc611a19b] [b_blk=1] ['sed mutation']
set -euo pipefail
cd "$(dirname "$0")/../../.."
PATH=${TOOLS:-build/tools/oss-cad-suite/bin}:$PATH
ref=${1:-dc611a19b}; blk=${2:-1}; mut=${3:-}; out=build/arb_eq; rm -rf "$out"; mkdir -p "$out"
git show "$ref:rtl/ds/nds_mr_arb.sv" > "$out/gold.sv"
# (REF without the 64-byte ports: they are added, the output 0)
grep -q mr_n16 "$out/gold.sv" || sed -i -e '0,/output logic        mr_n8,/s//output logic mr_n16, output logic mr_n8,/; 0,/output logic        a_wnext,/s//input logic a_n16, output logic a_wnext,/; s/^endmodule/assign mr_n16 = 1'"'"'b0; endmodule/' "$out/gold.sv"
cp rtl/ds/nds_mr_arb.sv "$out/gate.sv"
# (REF without a_w4: an input there without use, and 0 inside the new one, as nds_fabric drives it with A9_WG off)
grep -q a_w4 "$out/gold.sv" || { sed -i -e '0,/input  logic        a_n16,/s//input logic a_w4, input logic a_n16,/' "$out/gold.sv"
  sed -i -e 's/: b_w4_l) : a_w4;/: b_w4_l) : 1'"'"'b0;/' "$out/gate.sv"; grep -q "b_w4_l) : 1'b0;" "$out/gate.sv" || { echo "a_w4 not tied"; exit 2; }; }
[ -z "$mut" ] || { sed -i -e "$mut" "$out/gate.sv"; cmp -s "$out/gate.sv" rtl/ds/nds_mr_arb.sv && { echo "mutation not applied"; exit 2; }; }
cat > "$out/run.ys" <<Y
read_verilog -sv $out/gold.sv
chparam -set B_BLK $blk nds_mr_arb
hierarchy -top nds_mr_arb; proc; opt; rename nds_mr_arb gold; design -stash g
read_verilog -sv $out/gate.sv
chparam -set B_BLK $blk nds_mr_arb
hierarchy -top nds_mr_arb; proc; opt; setundef -zero -undriven; rename nds_mr_arb gate; design -stash h
design -copy-from g -as gold gold
design -copy-from h -as gate gate
miter -equiv -flatten -make_assert gold gate m
hierarchy -top m; opt -full
sat -verify -tempinduct -prove-asserts -set-init-zero -maxsteps 24 -show-inputs m
Y
if yosys -s "$out/run.ys" > "$out/log" 2>&1; then echo "arb_eq B_BLK $blk${mut:+ (mutated)}: EQUAL"; else grep -E "ERROR|proof did fail|FAIL" "$out/log" | head -3; echo "arb_eq B_BLK $blk${mut:+ (mutated)}: DIFFERENT"; exit 1; fi
