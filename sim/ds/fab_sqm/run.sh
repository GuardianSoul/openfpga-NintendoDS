#!/bin/bash
# nds_fabric SQ_M10K (GL_CUT 32): the queue's head from a memory block is the one from the MLAB wherever it is used: proven for every state (temporal induction, Yosys), two planted bugs refuted
cd "$(dirname "$0")" || exit 1; f=../../../rtl/ds/nds_fabric.sv; o=$(mktemp -d); trap 'rm -rf "$o"' EXIT; bad=0
# the model's lines are still the RTL's
while IFS= read -r l; do [ "$(grep -cF -- "$l" $f)" = 1 ] || { echo "not once in nds_fabric.sv: $l"; bad=1; }; done <<'L'
wire         sq_e  = sq_w == sq_r, sq_f = (sq_w ^ sq_r) == 6'd32;
assign       sq_mv = SS_Q != 0 && sq_tv && (sq_ev ? !sq_eq && !sq_f : sq_e && !sq_on);
always_ff @(posedge clk) begin if (sq_mv) sq_m[sq_w[4:0]] <= {sq_ta, sq_tb, sq_td}; sq_mq <= sq_m[sq_r[4:0]]; end
if (sq_mv) sq_w <= sq_w + 6'd1;
if (sq_on) begin if (fx_done) begin sq_on <= 1'b0; sq_r <= sq_r + 6'd1; end end
else if (!sq_e && !fr_own && !sd_fr) sq_on <= 1'b1;
L
n=$(grep -c 'sq_q\[' $f); u=$(grep -cE 'assign fx_(addr|be|wdata) +=  ?sq_on \? .*sq_q\[' $f)
[ "$n" = 3 ] && [ "$u" = 3 ] || { echo "the head is read at $n places, $u of them under sq_on"; bad=1; }
for m in "" -DMUT -DMUT2; do
  yosys -p "read_verilog -sv -formal $m prop.sv; prep -top prop; memory_map; opt -full; async2sync; dffunmap; sat -tempinduct -set-init-zero -maxsteps 6 -prove ok 1 -verify prop" > "$o/log" 2>&1
  if grep -q 'Induction step proven: SUCCESS' "$o/log"; then v=proven; elif grep -q 'model found for base case: FAIL' "$o/log"; then v=refuted; else v=open; fi
  w=refuted; [ -z "$m" ] && w=proven; [ $v = $w ] || bad=1; echo "${m:-as built}: $v"
done
[ $bad = 0 ] && echo PASS || { echo FAIL; exit 1; }
