#!/usr/bin/env bash
# sys_math1's NP1: proves that a root is in S_WAIT when it is due (s_n), whatever is written when; then with a root due four clocks earlier, which must fail
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd); w=$root/build/math1f; rm -rf "$w"; mkdir -p "$w"; cp "$root/rtl/sys/sys_ram.sv" "$root/rtl/sys/sys_math.sv" "$w"
PATH=build/tools/oss-cad-suite/bin:$PATH
cat > "$w/f.sv" <<'E2'
module f (input logic clk, rst, ph, we, input logic [3:0] be, wa, input logic [31:0] wdata);
    logic [31:0] rd, rq;
    sys_math1 #(.SQD(1), .DVD(1), .RM1(1), .NP1(1)) u (.clk, .rst, .ph, .we, .be, .wa, .wdata, .ra(4'd8), .re(1'b0), .rdata(rd), .res_q(rq));
    logic first = 1'b1; always_ff @(posedge clk) first <= 1'b0;
    always_comb if (first) assume (rst);
    always_ff @(posedge clk) if (!first && !rst) a_due: assert (!(u.s_n == 5'd0 && u.sst[0]));      // (S_ITER 1, S_WAIT 2, S_PRE 3)
endmodule
E2
cat > "$w/f.sby" <<'E2'
[options]
mode prove
[engines]
abc pdr
[script]
plugin -i slang
read_slang -DSYNTHESIS --top f --allow-use-before-declare sys_ram.sv sys_math.sv f.sv
prep -top f
memory_map
async2sync
chformal -assume -early
opt_clean
[files]
sys_ram.sv
sys_math.sv
f.sv
E2
run() { (cd "$w" && sby -f -d "$1" f.sby > "$1.log" 2>&1) && r=PASS || r=FAIL; echo "$1: $(sed -n 's/.*Status returned by engine: //p' "$w/$1.log")"; }
run proof; [ "$r" = PASS ]
n=$(grep -c "DVD ? 5'd26 : 5'd23" "$w/sys_math.sv"); [ "$n" = 2 ]; sed -i "s/DVD ? 5'd26 : 5'd23/5'd22/" "$w/sys_math.sv"
run planted; [ "$r" = FAIL ] && grep -q 'returned by engine: FAIL' "$w/planted.log"
