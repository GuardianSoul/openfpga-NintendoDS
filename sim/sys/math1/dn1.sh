#!/usr/bin/env bash
# sys_math1's DN1 (the divisor's halves in one RAM and a register) beside the version with two RAMs, as NDSPlay has the unit: for all writes, reads and resets at any clock, from equal
# registers and RAMs, the same registers and outputs a clock later, so for good (Yosys, induction over one clock). Its three planted bugs must be refuted.   sim/sys/math1/dn1.sh
set -uo pipefail; root=$(cd "$(dirname "$0")/../../.." && pwd); Y=${YOSYS:-build/tools/oss-cad-suite/bin/yosys}; w=$(mktemp -d); trap 'rm -rf "$w"' EXIT; rc=0
cat > "$w/f.sv" <<'E2'
`define E(x) (o.x == n.x)
module f (input logic clk, rst, ph, we, re, input logic [3:0] be, wa, ra, input logic [31:0] wdata, output logic ok);
    logic [31:0] od, oq, nd, nq;
    sys_math1 #(.SQD(1), .DVD(1), .RM1(1), .NP1(1), .DN1(0)) o (.clk, .rst, .ph, .we, .be, .wa, .wdata, .ra, .re, .rdata(od), .res_q(oq));
    sys_math1 #(.SQD(1), .DVD(1), .RM1(1), .NP1(1), .DN1(1)) n (.clk, .rst, .ph, .we, .be, .wa, .wdata, .ra, .re, .rdata(nd), .res_q(nq));
    // the divisor's halves as the division wants them
    wire [31:0] L = o.d_zl ? 32'd0 : o.g_dn2.u_den_l.mem[1];
    wire [31:0] H = o.m2 ? (o.d_zh ? 32'd0 : o.g_dn2.u_den_h.mem[1]) : {32{o.d_sl}};
    logic m, d; integer i;
    always_comb begin
        m = o.g_dn2.u_den_l.mem[0] == 32'd1 && o.g_dn2.u_den_l.mem[2] == 32'd0 && &o.g_dn2.u_den_l.mem[3] && o.g_dn2.u_den_h.mem[2] == 32'd0 && &o.g_dn2.u_den_h.mem[3]
            && n.g_dn1.u_den.mem[0] == 32'd1 && n.g_dn1.u_den.mem[2] == 32'd0 && &n.g_dn1.u_den.mem[3]
            && n.g_dn1.u_den.mem[1] == o.g_dn2.u_den_l.mem[1] && n.g_dn1.u_den.mem[5] == o.g_dn2.u_den_h.mem[1] && `E(u_quo.mem);
        for (i = 0; i < 4; i = i + 1) m &= `E(g_np1.u_np.mem[i]);
        for (i = 0; i < 16; i = i + 1) m &= `E(g_rm1.u_res.mem[i]);
        case (o.dst)                            // 0 D_IDLE, 1 D_SETUP, 2 D_ITER, 3 D_FIX, 4 D_WAIT, 5 D_ONE, 6 D_H1, 7 D_H2
            3'd7: d = n.den_l == H;
            3'd1, 3'd2, 3'd3, 3'd4: d = n.den_l == L && n.den_h == H && o.den_l == L && o.den_h == H && `E(flip);
            3'd5: d = n.den_l == 32'd1 && n.den_h == 32'd0 && !n.flip && o.den_l == (o.dneg ? 32'hFFFF_FFFF : 32'd1) && o.den_h == {32{o.dneg}} && o.flip == (o.r[63] == o.dneg);
            default: d = 1'b1;                  // (flip is not looked at there, nor for the next one)
        endcase
    end
    assign ok = m && d && od == nd && oq == nq && `E(divcnt) && `E(sqrtcnt) && `E(n_vl) && `E(n_vh) && `E(n_sl) && `E(n_sh) && `E(d_zl) && `E(d_zh)
        && `E(d_sl) && `E(d_sh) && `E(n_min) && `E(d_m1) && `E(sst) && `E(s_n) && `E(dst) && `E(wh) && `E(ih) && `E(il) && `E(nf) && `E(npq) && `E(g_np1.nh) && `E(r) && `E(eq)
        && `E(sit) && `E(srem) && `E(sacc) && `E(bq) && `E(br) && `E(bs) && `E(cq) && `E(cr) && `E(cs) && `E(q_neg) && `E(q_m0) && `E(q_eq) && `E(q_one) && `E(r_neg)
        && `E(qw) && `E(lw) && `E(sel) && `E(cin);
endmodule
E2
one() { # name, 1: must hold, 0: must be refuted, define
    "$Y" -m slang -p "read_slang -DSYNTHESIS $3 --top f --allow-use-before-declare $root/rtl/sys/sys_ram.sv $root/rtl/sys/sys_math.sv $w/f.sv
prep -top f -flatten; memory_map; opt -full; async2sync; opt_clean; stat; sat -tempinduct -maxsteps 1 -set-at 1 ok 1 -prove ok 1 -verify" > "$w/$1.log" 2>&1
    if grep -q "Induction step proven: SUCCESS" "$w/$1.log"; then r=1; elif grep -q "proof did fail\|model found for base case\|Reached maximum number of time steps" "$w/$1.log"; then r=0; else r=x; fi
    [ "$r" = "$2" ] && echo "$1: $([ $r = 1 ] && echo 'the same for all inputs, proven' || echo 'refuted (caught)') $(date +%T)" || { echo "$1: WRONG ($r)"; tail -n 6 "$w/$1.log" | cut -c1-300; rc=1; }
    [ -n "${KEEP:-}" ] && cp "$w/$1.log" "$KEEP/"
}
one dn1 1 ""; for x in R C F; do one "dn1-$x" 0 "-DSYS_MATH1_DN${x}_MUT"; done
[ $rc = 0 ] && echo "DN1 PASS" || echo "DN1 FAIL"; exit $rc
