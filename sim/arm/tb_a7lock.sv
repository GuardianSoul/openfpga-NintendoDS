// Clock-exact lockstep of rtl/arm/arm7_ds.sv against an earlier revision (arm7_ref, sim/arm/tools/a7lock_test.sh).
// Both run from one memory answered to the reference's requests: code is a hash of the address, biased to the
// rare instruction groups (r15 as an operand, LDM/STM forms, long multiplies, SWP, PSR writes, SWI, undefined),
// with random waits, IRQ, FIQ, wake and run. Every clock, every output the core shows outside must be the same.
`timescale 1ns/1ps
module tb_a7lock;
  parameter int MULH = 0, TMX = 0, REFMULH = 0, LOGA = 0, LAR = 0;
  logic clk = 0; always #1 clk = !clk;
  logic rst = 1, run = 1, irq = 0, fiq = 0, wake = 0, i_ok = 0, d_ok = 0;
  logic [31:0] i_rdata = 0, d_rdata = 0, reset_pc = 0;
  int unsigned seed = 1;
  longint cycles = 2000000, n = 0;

  typedef struct packed {
    logic i_req; logic [31:0] i_addr; logic d_req; logic d_we; logic [3:0] d_be; logic [31:0] d_addr, d_wdata;
    logic wen; logic [4:0] wa; logic [31:0] wd; logic ret; logic [31:0] pc, cpsr; logic halted;
  } out_t;
  out_t a, b;
`ifdef A7_RHW
  localparam bit RHW = 1'b1;
`else
  localparam bit RHW = 1'b0;
`endif
  logic hs_a, hs_b;
  arm7_ref #(.RHW(RHW), .MULH(REFMULH != 0)) u_ref (.i_hs(hs_a), .i_rhw(hs_a ? i_rdata[31:16] : i_rdata[15:0]), .clk, .rst, .run, .reset_pc, .hivecs(1'b0), .irq, .fiq, .wake,
    .i_req(a.i_req), .i_addr(a.i_addr), .i_rdata, .i_ok, .d_req(a.d_req), .d_we(a.d_we), .d_be(a.d_be), .d_addr(a.d_addr),
    .d_wdata(a.d_wdata), .d_rdata, .d_ok, .dbg_wen(a.wen), .dbg_wa(a.wa), .dbg_wd(a.wd), .dbg_retire(a.ret),
    .dbg_pc(a.pc), .dbg_cpsr(a.cpsr), .dbg_halted(a.halted));
  arm7_ds #(.RHW(RHW), .MULH(MULH != 0), .TMX(TMX != 0)
`ifdef A7_ROOM
    , .LOGA(LOGA != 0), .LAR(LAR != 0)
`endif
    ) u_new (.i_hs(hs_b), .i_rhw(hs_b ? i_rdata[31:16] : i_rdata[15:0]), .clk, .rst, .run, .reset_pc, .hivecs(1'b0), .irq, .fiq, .wake,
    .i_req(b.i_req), .i_addr(b.i_addr), .i_rdata, .i_ok, .d_req(b.d_req), .d_we(b.d_we), .d_be(b.d_be), .d_addr(b.d_addr),
    .d_wdata(b.d_wdata), .d_rdata, .d_ok, .dbg_wen(b.wen), .dbg_wa(b.wa), .dbg_wd(b.wd), .dbg_retire(b.ret),
    .dbg_pc(b.pc), .dbg_cpsr(b.cpsr), .dbg_halted(b.halted));

  function automatic logic [31:0] mix(input logic [31:0] x);
    logic [31:0] h;
    h = (x ^ seed) * 32'h9E3779B1; h ^= h >> 15; h *= 32'h85EBCA77; h ^= h >> 13; h *= 32'hC2B2AE3D; h ^= h >> 16;
    return h;
  endfunction
  // +thumb: in Thumb state the code is Thumb code, two halfwords a word, few of them branches or undefined, and one in four ARM words is a BX
  bit thumb = 0;
  function automatic logic [15:0] th(input logic [15:0] t, input logic [2:0] p);
    if (t[15:12] >= 4'hD && p != 3'd0) t[15:12] = {2'b01, t[1:0]};
    return t;
  endfunction
  // one instruction per word address; r15 comes up as any 4-bit register field does, more often for Rd/Rn
  function automatic logic [31:0] code(input logic [31:0] addr);
    logic [31:0] h, r, w;
    logic [3:0] c;
    h = mix({addr[31:2], 2'b00} ^ (32'(n >> 10) * 32'h01000193)); r = mix(h);   // the code changes every 1,024 clocks: no trap in a loop
    c = (h[31:29] == 3'd0) ? h[28:25] : 4'hE;         // mostly unconditional
    if (h[24:22] == 3'd0) begin r[15:12] = 4'hF; end  // Rd = r15
    if (h[21:19] == 3'd0) begin r[19:16] = 4'hF; end  // Rn = r15
    if (h[18:16] == 3'd0) begin r[3:0]   = 4'hF; end  // Rm = r15
    case (h[7:0]) inside
      [8'd0:8'd59]:    w = {c, 3'b001, r[24:0]};                                  // DP immediate
      [8'd60:8'd99]:   w = {c, 3'b000, r[24:5], r[4] & 1'b0, r[3:0]};             // DP immediate shift
      [8'd100:8'd119]: w = {c, 3'b000, r[24:8], 1'b0, r[6:5], 1'b1, r[3:0]};      // DP register shift
      [8'd120:8'd149]: w = {c, 2'b01, r[25:0]} & 32'hFFFF_FFEF;                   // LDR/STR
      [8'd150:8'd164]: w = {c, 3'b000, r[24:20], r[19:12], r[11:8], 1'b1, r[6:5] | 2'b01, 1'b1, r[3:0]};   // LDRH etc.
      [8'd165:8'd194]: w = {c, 3'b100, r[24:0]};                                  // LDM/STM
      [8'd195:8'd204]: w = {c, 6'b000000, r[21:20], r[19:8], 4'b1001, r[3:0]};    // MUL/MLA
      [8'd205:8'd214]: w = {c, 5'b00001, r[22:20], r[19:8], 4'b1001, r[3:0]};     // long multiply
      [8'd215:8'd219]: w = {c, 5'b00010, r[22], 2'b00, r[19:12], 8'h09, r[3:0]};  // SWP
      [8'd220:8'd224]: w = {c, 5'b00010, r[22], 2'b00, 4'hF, r[15:12], 12'h000};  // MRS
      [8'd225:8'd232]: w = {c, 5'b00010, r[22], 2'b10, r[19:16], 4'hF, 8'h00, r[3:0]};  // MSR register
      [8'd233:8'd237]: w = {c, 5'b00110, r[22], 2'b10, r[19:16], 4'hF, r[11:0]};  // MSR immediate
      [8'd238:8'd243]: w = {c, 20'h12FFF, 4'h1, r[3:0]};       // BX
      [8'd244:8'd249]: w = {c, 3'b101, r[24], 16'd0, r[7:0]};                     // B, BL: near
      [8'd250:8'd251]: w = {c, 4'hF, r[23:0]};                                    // SWI
      default:         w = r;                                                     // anything
    endcase
    if (thumb) w = u_ref.cpsr[5] ? {th(r[31:16], h[10:8]), th(r[15:0], h[13:11])} : h[9:8] == 2'd0 ? {28'hE12FFF1, r[3:0]} : w;
    // LAR: an ARM7 instruction that may not name r15 (a shift amount, any register of a multiply, a SWP's stored one) reads whatever the
    // spare index 15 was given last, and a load leaves another word there: those get r14
    if (LAR != 0 && w[27:25] == 3'b000) begin
      if (w[4] && !w[7] && w[11:8] == 4'hF) w[8] = 1'b0;
      if (w[24] == 1'b0 && w[7:4] == 4'b1001) begin
        for (int i = 0; i < 20; i += 4) if (i != 4 && w[i +: 4] == 4'hF) w[i] = 1'b0;
      end
      if (w[24:23] == 2'b10 && w[7:4] == 4'b1001 && w[3:0] == 4'hF) w[0] = 1'b0;
    end
    return w;
  endfunction

  // data memory: 4,096 words written over the hash
  logic [31:0] dm [0:4095]; logic dv [0:4095];
  logic [31:0] ad;
  int unsigned st_cnt [0:31];
  longint errs = 0, rets = 0, reqs = 0, wrs = 0;
  // +run1: run stays high (the lockstep then covers every clock without a DMA holding the ARM7). +lost: count the
  // new core's lost answers, d_ok for its data request arriving while it does not commit (ph 0 or run low with ph 0):
  // the old stop (run falling between the ask and the answer) lost them and asked again, which the ARM7 port took as
  // a new access each time (NDSPlay061's firmware start-up livelock, rtl/arm/arm7_ds.sv go_c)
  bit run1 = 0, lostchk = 0;
  logic nd_q = 0;
  longint lost = 0, asks = 0;
  // a load asked and not answered: the new core must hold its address and byte enables, and ask the same again (nds_arm7_port LDH)
  logic        hv = 0;
  logic [31:0] ha;
  logic [3:0]  hb;
  longint      holds = 0, herr = 0;       // loads asked again; broken holds
  always @(negedge clk) begin
    if (rst) hv <= 0;
    else begin
      if (hv && (b.d_addr !== ha || b.d_be !== hb || (b.d_req && b.d_we))) begin
        herr <= herr + 1; if (herr < 3) $display("HOLD clk %0d: %h be %b, now %h be %b we %b", n, ha, hb, b.d_addr, b.d_be, b.d_we);
      end
      if (b.d_req && !b.d_we) begin hv <= 1; ha <= b.d_addr; hb <= b.d_be; if (hv) holds <= holds + 1; end
      else if (nd_q && d_ok) hv <= 0;
    end
  end
  // long multiplies ended, with a carry out of the product's low word, and whose last step waited for its fetch (with that carry)
  longint lm = 0, lm_c = 0, lm_w = 0, lm_wc = 0;
  logic lwq = 0;
  wire signed [65:0] lpr = $signed({u_ref.e_mull && u_ref.ins[22] && u_ref.sho[31], u_ref.sho}) * $signed({u_ref.e_mull && u_ref.ins[22] && u_ref.opc[31], u_ref.opc});
  wire [31:0] lll = u_ref.sho[15:0] * u_ref.opc[15:0];
  wire [15:0] lmid = u_ref.sho[31:16] * u_ref.opc[15:0] + u_ref.sho[15:0] * u_ref.opc[31:16];
  wire [32:0] llow = {1'b0, lll} + {1'b0, lmid, 16'd0};
  always @(negedge clk) if (!rst) begin
    if (u_ref.ph && u_ref.e_v && u_ref.e_mull && u_ref.es == 3'd2) begin
      if (u_ref.adv) begin lm <= lm + 1; lm_c <= lm_c + 64'(llow[32]); lm_w <= lm_w + 64'(lwq); lm_wc <= lm_wc + 64'(lwq && llow[32]); lwq <= 0; end
      else if (u_ref.go_c && !u_ref.halted) lwq <= 1;
    end
    if (REFMULH == 0 && u_ref.es == 3'd6 && u_ref.prod_q !== lpr[63:0] && u_ref.ph) $error("tb: the bench's own product differs");
  end
  // LAR writes a loaded register twice, the word as it came and in the next cycle the turned one, so there the 31 registers are compared
  // whenever an instruction ends, and not write by write. A reset between the two leaves the word as it came: the bench evens that out.
  // In the last cycle of a load into r15 that is no aligned word the fetch, which nobody uses, must ask for the next code word once more
  logic [31:0] ra [0:31], rb [0:31];
  logic        rdiff;
  wire         odd15 = LAR != 0 && u_ref.es == 3'd2 && u_ref.e_v && u_ref.e_ldpc && (u_ref.addr[1:0] != 2'd0 || u_ref.msz != 2'd2);
  logic [31:0] seqa = 0;                                                    // the reference's fetch address before that cycle
  // r15 as Rn or Rm of a data instruction with a register shift must read as the instruction's address + 12, in both cores
  longint      c_r15n = 0, c_r15m = 0, c_r15e = 0;
  always @(negedge clk) begin
    if (!odd15) seqa <= a.i_addr;
    // (but for TST, TEQ, CMP, CMN with Rd = r15, the old P forms: both cores read the address + 4 there)
    if (!rst && n > 16 && u_ref.e_v && u_ref.e_sr && u_ref.es == 3'd2 && u_ref.ph && u_ref.adv && !(u_ref.rd == 4'hF && u_ref.ins[24:23] == 2'b10 && u_ref.ins[20])) begin
      if (u_ref.rn == 4'hF && !(u_ref.ins[24:23] == 2'b11 && u_ref.ins[21])) begin
        c_r15n <= c_r15n + 1; if (u_ref.a !== u_ref.pc_e + 12 || u_new.a !== u_ref.pc_e + 12) begin c_r15e <= c_r15e + 1; $display("DIFF clk %0d: Rn = r15 (ins %h, T %b) reads %h, %h, not %h", n, u_ref.ins, u_ref.cpsr[5], u_ref.a, u_new.a, u_ref.pc_e + 12); end
      end
      if (u_ref.rm == 4'hF) begin
        c_r15m <= c_r15m + 1; if (u_ref.rf[15] !== u_ref.pc_e + 12 || u_new.rf[15] !== u_ref.pc_e + 12) begin c_r15e <= c_r15e + 1; $display("DIFF clk %0d: Rm = r15 (ins %h, T %b) reads %h, %h, not %h", n, u_ref.ins, u_ref.cpsr[5], u_ref.rf[15], u_new.rf[15], u_ref.pc_e + 12); end
      end
    end
  end
  longint      c_t = 0, c_tld [0:31], c_top [0:31];                         // the same of Thumb code: instructions, loads, data processing
  longint      c_ld [0:31], c_op [0:31], c_sw [0:7], c_15 = 0, c_odd = 0;   // loads by size, sign and address; logic by opcode and S; SWP(B) by address
  initial begin
    for (int i = 0; i < 32; i++) begin ra[i] = 0; rb[i] = 0; c_ld[i] = 0; c_op[i] = 0; c_tld[i] = 0; c_top[i] = 0; end
    for (int i = 0; i < 8; i++) c_sw[i] = 0;
  end
  always @(negedge clk) if (!rst && u_ref.adv && u_ref.e_v) begin
    if (u_ref.cpsr[5]) begin
      c_t <= c_t + 1;
      if (u_ref.e_mem && u_ref.is_load && u_ref.es == 3'd2) c_tld[{u_ref.msz, u_ref.msg, u_ref.addr[1:0]}] <= c_tld[{u_ref.msz, u_ref.msg, u_ref.addr[1:0]}] + 1;
      if (u_ref.k == 4'd0 && u_ref.e_end) c_top[{u_ref.ins[24:21], u_ref.ins[20]}] <= c_top[{u_ref.ins[24:21], u_ref.ins[20]}] + 1;
    end
    if (u_ref.e_mem && u_ref.is_load && u_ref.es == 3'd2 && u_ref.rd != 4'hF) c_ld[{u_ref.msz, u_ref.msg, u_ref.addr[1:0]}] <= c_ld[{u_ref.msz, u_ref.msg, u_ref.addr[1:0]}] + 1;
    if (u_ref.e_swp && u_ref.es == 3'd2) c_sw[{u_ref.ins[22], u_ref.addr[1:0]}] <= c_sw[{u_ref.ins[22], u_ref.addr[1:0]}] + 1;
    if (u_ref.k == 4'd0 && u_ref.e_end) c_op[{u_ref.ins[24:21], u_ref.ins[20]}] <= c_op[{u_ref.ins[24:21], u_ref.ins[20]}] + 1;
  end
  always @(negedge clk) if (!rst && u_ref.step && u_ref.es == 3'd2) begin if (odd15) c_odd <= c_odd + 1; else c_15 <= c_15 + 1; end
  initial begin
    thumb = $test$plusargs("thumb") != 0;
    void'($value$plusargs("seed=%d", seed)); void'($value$plusargs("cycles=%d", cycles));
    run1 = $test$plusargs("run1"); lostchk = $test$plusargs("lost");
    for (int i = 0; i < 4096; i++) dv[i] = 1'b0;
    for (int i = 0; i < 32; i++) st_cnt[i] = 0;
  end
  always @(posedge clk) begin
    int unsigned rw;
    n <= n + 1;
    rw = $urandom(seed + 32'(n));
    if (n % 300000 < 8) begin rst <= 1; reset_pc <= (rw[0] ? 32'h0 : {8'h02, 22'(mix(32'(n)) >> 2), 2'b00}); end else rst <= 0;
    irq <= rw[9:0] == 10'd1 || (irq && rw[12:10] != 3'd0);
    fiq <= rw[12:0] == 13'd3 || (fiq && rw[15:13] != 3'd0);
    wake <= rw[9:0] == 10'd7;
    run <= run1 || (run ? rw[13:0] != 14'd9 : rw[3:0] != 4'd2);   // (+run1: no DMA, run held high)
    // (+lost: the memory answers the new core, which then runs alone; the reference's differences do not count)
    i_ok <= (lostchk ? b.i_req : a.i_req) && rw[17:16] != 2'd0;
    i_rdata <= code(lostchk ? b.i_addr : a.i_addr);
    d_ok <= (lostchk ? b.d_req : a.d_req) && rw[19:18] != 2'd0;
    ad = lostchk ? b.d_addr : a.d_addr;
    d_rdata <= dv[ad[13:2]] ? dm[ad[13:2]] : mix(ad ^ 32'h5A5A5A5A);
    if ((lostchk ? b.d_req && b.d_we : a.d_req && a.d_we) && rw[19:18] != 2'd0) begin
      logic [31:0] w;
      w = dv[ad[13:2]] ? dm[ad[13:2]] : mix(ad ^ 32'h5A5A5A5A);
      for (int i = 0; i < 4; i++) if (lostchk ? b.d_be[i] : a.d_be[i]) w[i*8 +: 8] = lostchk ? b.d_wdata[i*8 +: 8] : a.d_wdata[i*8 +: 8];
      dm[ad[13:2]] <= w; dv[ad[13:2]] <= 1'b1; wrs <= wrs + 1;
    end
    nd_q <= b.d_req && !rst;
    if (lostchk && nd_q && d_ok && !rst) begin asks <= asks + 1; if (!u_new.ph) lost <= lost + 1; end
    if (lostchk ? b.ret : a.ret) rets <= rets + 1;
    if (a.d_req) reqs <= reqs + 1;
    st_cnt[int'(u_ref.es)] <= st_cnt[int'(u_ref.es)] + 1;
    if (n >= cycles) begin
      $write("states:"); for (int i = 0; i < 19; i++) $write(" %0d", st_cnt[i]); $write("\n");
      $display("cycles %0d, %0d retired, %0d data requests, %0d writes, %0d differences", n, rets, reqs, wrs, errs);
      $display("long multiplies %0d, %0d with a carry between the words, %0d waited in their last step, %0d both", lm, lm_c, lm_w, lm_wc);
      $display("loads asked again %0d, broken holds %0d", holds, herr);
      if (LAR != 0 || LOGA != 0) begin
        int none; none = 0;
        for (int i = 0; i < 32; i++) begin
          if (i == 0) $write("states: loads by size, sign, address:");
          if (i < 20) $write("%s%0d", i % 4 == 0 && i != 0 ? " | " : " ", c_ld[i]);
          if (c_ld[i] == 0 && (i < 16 || (i < 20))) none++;            // (a signed word does not exist)
        end
        $write("\nstates: SWP, SWPB by address:"); for (int i = 0; i < 8; i++) begin $write(" %0d", c_sw[i]); if (c_sw[i] == 0) none++; end
        $write("\nstates: data processing by opcode, S:"); for (int i = 0; i < 32; i++) begin $write(" %0d", c_op[i]); if (c_op[i] == 0 && !(i[4:3] == 2'b10 && !i[0])) none++; end
        $write("\nstates: Thumb %0d; its loads:", c_t); for (int i = 0; i < 20; i++) $write("%s%0d", i % 4 == 0 && i != 0 ? " | " : " ", c_tld[i]);
        $write("\nstates: Thumb's data processing by opcode, S:"); for (int i = 0; i < 32; i++) $write(" %0d", c_top[i]);
        $write("\nstates: r15 with a register shift: %0d as Rn, %0d as Rm, %0d not the address + 12", c_r15n, c_r15m, c_r15e);
        errs = errs + c_r15e; if (c_r15n == 0 || c_r15m == 0) none++;
        $display("\nstates: loads into r15: %0d aligned words, %0d others; %0d kinds never seen", c_15, c_odd, none);
        if (none != 0 || c_15 == 0) begin errs = errs + 1; $display("DIFF: not every kind of instruction ran"); end
      end
      if (lostchk) $display("lost answers: %0d of %0d answered data requests (new core)", lost, asks);
      if (herr != 0 || (lostchk ? lost != 0 : errs != 0)) $display("TEST FAILED"); else $display("TEST PASSED");
      $finish;
    end
  end
`ifdef A7LOCK_UND
  // (THUMB_REF runs: the last Thumb undefined instruction that the reference's old decoder lets fail its condition
  // (EQ with Z clear) while the new side traps it, reported at the first difference)
  longint und_clk = -1;
  always @(negedge clk) if (!rst && u_ref.e_v && u_ref.es == 0 && u_ref.k == 4'd12 && !u_ref.e_ok && u_new.e_ok) und_clk <= n;
`endif
  always @(negedge clk) begin
    if (a.wen) ra[a.wa] = a.wd;
    if (b.wen) rb[b.wa] = b.wd;
    if (rst && LAR != 0) for (int i = 0; i < 32; i++) begin u_new.rf[i] = u_ref.rf[i]; rb[i] = ra[i]; end
    rdiff = 1'b0;
    if (LAR != 0 && a.ret) for (int i = 0; i < 32; i++) if (ra[i] !== rb[i]) rdiff = 1'b1;
  if (!rst && n > 16) begin
    logic d;
    d = a.i_req !== b.i_req || a.d_req !== b.d_req || (LAR == 0 && a.wen !== b.wen) || rdiff || a.ret !== b.ret || a.halted !== b.halted ||
        (a.i_req && b.i_addr !== (odd15 ? seqa : a.i_addr)) ||
        (a.d_req && (a.d_we !== b.d_we || a.d_addr !== b.d_addr || (a.d_we && (a.d_be !== b.d_be || a.d_wdata !== b.d_wdata)))) ||
        (LAR == 0 && a.wen && (a.wa !== b.wa || a.wd !== b.wd)) || (a.ret && (a.pc !== b.pc || a.cpsr !== b.cpsr));
    if (d && !lostchk) begin   // (+lost: the reference does not see the memory, so it drifts)
      errs <= errs + 1;
      if (errs < 3) begin
        $display("DIFF clk %0d: st %0d/%0d ins %h k %0d", n, u_ref.es, u_new.es, u_ref.ins, u_ref.k);
`ifdef A7LOCK_UND
        if (errs == 0) $display("DIFF first: the last Thumb undefined instruction the reference skips (EQ, Z clear) was at clk %0d", und_clk);
`endif
        $display("  ref %h\n  new %h", a, b);
        for (int i = 0; i < 32; i++) if (rdiff && ra[i] !== rb[i]) $display("  ref register %0d %h, new %h", i, ra[i], rb[i]);
      end
      if (errs > 20) begin $display("TEST FAILED (stopped)"); $finish; end
    end
  end
  end
endmodule
