// sim/ds/gx_port: nds_gpu3d's port for posted GX words (dx_*), random streams. Three copies of the unit take the same list:
//   old   the version in OLD_ROOT (module nds_gpu3d_old), off   this one with GX_NOGAP, GX_EFLOOR, GX_SKID2 at 0,
//   on    all three at 1.
// OLD_ON=1 (GX_GLD): the old version with the three at 1 instead, `off` stays as it is, and on has GX_GLD too: old = on in every
// clock (the port's outputs, g_* while a word is there, the front's whole state), beside the entries.
// TSP2=1 (with OLD_ON=1): on has G3D_TSP's second bit too
// old = off in every clock (the port's outputs and g_*), and on = off in the entries the GX front stages, in order.
// Then streams of 40 words that make 1-4 entries each: clocks a word (DS, hwref gxwords v1: 1 + entries system cycles)
`timescale 1ns/1ps
package gxp_list;
  localparam int K_DX = 0, K_RD = 1, K_GEN = 2, K_WAIT = 3;
  localparam int MAXN = 200000;
  int n_it = 0; int it_k [MAXN]; int it_g [MAXN]; int it_t [MAXN]; logic [11:2] it_a [MAXN]; logic [31:0] it_d [MAXN];
endpackage

module gxp_drv #(parameter int KIND = 0, parameter bit OLD_ON = 1'b0, parameter bit TSP2 = 1'b0) (input logic clk, clk_2x, rst, go, output logic fin, output logic [63:0] sig, output logic [319:0] sg2);
  import gxp_list::*;
  logic io_req, io_ack, dx_valid, dx_ready, dx_idle, geom_en; logic [11:2] a; logic [31:0] wd, rd; logic io_we; logic tick;
  always_ff @(posedge clk) tick <= rst ? 1'b0 : !tick;
  `define GXP_PORTS .clk, .clk_2x, .rst, .tick, .geom_en, .rend_en(1'b1), .io_req, .io_we, .io_be(4'hF), .io_addr(a), .io_wdata(wd), \
      .io_ack, .io_rdata(rd), .dx_valid, .dx_ready, .dx_idle
  generate if (KIND == 0) begin : g
    nds_gpu3d_old #(.GX_NOGAP(OLD_ON), .GX_EFLOOR(OLD_ON), .GX_SKID2(OLD_ON)) u (`GXP_PORTS);
  end else begin : g
    nds_gpu3d #(.GX_NOGAP(KIND == 2), .GX_EFLOOR(KIND == 2), .GX_SKID2(KIND == 2), .GX_GLD(KIND == 2 && OLD_ON), .TSP2(KIND == 2 && TSP2)) u (`GXP_PORTS);
  end endgenerate
  logic want; int i, gap, since, st;
  logic [31:0] nz; always_ff @(posedge clk) nz <= rst ? 32'h2545F491 : {nz[30:0], nz[31] ^ nz[21] ^ nz[1] ^ nz[0]};
  assign dx_valid = want && dx_ready;                                   // (nds_fabric: only with dx_ready)
  // everything the port shows or hands the engine
  assign sig = {io_ack, dx_valid, dx_ready, dx_idle, g.u.g_busy, g.u.g_req, g.u.g_we, g.u.g_dx, g.u.g_addr, g.u.g_wpre[13:0], g.u.g_wdata}
             ^ {rd, 11'd0, g.u.g_wpre};
  // OLD_ON: the same without g_*'s contents while nothing is there, and what the front holds
  assign sg2 = {io_ack, rd, dx_valid, dx_ready, dx_idle, g.u.g_busy, g.u.g_req, g.u.g_dx, g.u.g_busy && g.u.g_rd,
                g.u.g_busy ? {g.u.g_we, g.u.g_be, g.u.g_addr, g.u.g_wdata, g.u.g_wpre} : 66'd0, g.u.sk_v, g.u.g_wait, g.u.g_ack,
                g.u.u_geom.u_front.ram_we, g.u.u_geom.u_front.ram_we ? g.u.u_geom.u_front.ram_wd : 40'd0, g.u.u_geom.gxstat,
                g.u.u_geom.u_front.pk_w, g.u.u_geom.u_front.pk_p, g.u.u_geom.u_front.pk_pc, g.u.u_geom.u_front.pk_tp, g.u.u_geom.zerodot, g.u.u_geom.zdw};
  int tacc [$];                                                          // the clock each timed word was taken
  int cyc = 0;
  always_ff @(posedge clk) cyc <= cyc + 1;
  always_ff @(posedge clk) begin
    io_req <= 1'b0; since <= since + 1;
    if (rst || !go) begin want <= 1'b0; i <= 0; gap <= 0; since <= 99; st <= 0; fin <= 1'b0; geom_en <= 1'b1; io_we <= 1'b0; a <= '0; wd <= '0; end
    else if (st == 0) begin                                              // the next item
      if (OLD_ON) begin a <= 10'(nz); wd <= nz >> 7; io_we <= nz[31]; end  // (the fabric's other accesses pass on the same wires)
      if (i == n_it) fin <= 1'b1;
      else case (it_k[i])
        K_DX: if (since + 1 >= it_g[i]) begin want <= 1'b1; a <= it_a[i]; wd <= it_d[i]; io_we <= 1'b1; st <= 1; end
        K_RD: if (dx_idle) begin io_req <= 1'b1; io_we <= 1'b0; a <= 10'h180; st <= 2; end            // GXSTAT, held by gx_hold until dx_idle
        K_GEN: if (dx_idle) begin geom_en <= it_d[i][0]; i <= i + 1; end
        default: if (since >= int'(it_d[i])) begin i <= i + 1; since <= 0; end                         // a pause
      endcase
    end else if (st == 1) begin
      if (dx_ready) begin want <= 1'b0; since <= 1; if (it_t[i] != 0) tacc.push_back(cyc); i <= i + 1; st <= 0; end
    end else begin
      if (OLD_ON && !io_req) begin a <= 10'(nz); wd <= nz >> 7; io_we <= nz[31]; end   // (a parked read: the bus goes on)
      if (io_ack) begin i <= i + 1; st <= 0; since <= 1; end
    end
  end
  // GX_EFLOOR at work: a word that could load but for the floor, in the floor's last clock, by the entries of the word before
  int fl_last [8]; initial foreach (fl_last[n]) fl_last[n] = 0;
  // and the rule itself, on every word of the random list: no word loads sooner after the one before than the DS's 1 + entries system
  // cycles (counted here from the loads and the entries, not from the port's own limit)
  int fast = 0, sp = 99; logic [2:0] ln = 0;
  generate if (KIND == 2) begin : f
    always_ff @(posedge clk) if (!rst && (g.u.sk_v || dx_valid) && (!g.u.g_busy || g.u.ng_cond) && g.u.fl_t + 4'd1 == g.u.fl_lim) fl_last[g.u.fl_ne] <= fl_last[g.u.fl_ne] + 1;
    wire [2:0] ln_n = g.u.g_cmpl ? g.u.g_wents : ln;
    always_ff @(posedge clk) if (!rst) begin
      ln <= g.u.g_pload ? 3'd0 : ln_n; sp <= g.u.g_pload ? 1 : sp + 1;
      if (g.u.g_pload && ln_n != 0 && sp < 2 * (1 + int'(ln_n))) fast <= fast + 1;
    end
  end endgenerate
  logic [39:0] ent [$];
  always_ff @(posedge clk) if (!rst && g.u.u_geom.u_front.ram_we) ent.push_back(g.u.u_geom.u_front.ram_wd);
endmodule


module tb_gx_port;
  import gxp_list::*;
  parameter int N = 30000; parameter int SEED = 1; parameter bit OLD_ON = 1'b0; parameter bit TSP2 = 1'b0;
  logic clk = 0, clk_2x = 0, rst = 1, go = 0;
  always #3.75 clk_2x = !clk_2x;
  always @(posedge clk_2x) clk = !clk;
  logic [63:0] s0, s1, s2; logic f0, f1, f2; logic [319:0] t0a, t1a, t2a;
  gxp_drv #(0, OLD_ON) d0 (.clk, .clk_2x, .rst, .go, .fin(f0), .sig(s0), .sg2(t0a));
  gxp_drv #(1) d1 (.clk, .clk_2x, .rst, .go, .fin(f1), .sig(s1), .sg2(t1a));
  gxp_drv #(2, OLD_ON, TSP2) d2 (.clk, .clk_2x, .rst, .go, .fin(f2), .sig(s2), .sg2(t2a));

  int unsigned r = 32'(SEED) * 2654435761;
  function automatic int unsigned rnd(input int unsigned m); r = r * 1664525 + 1013904223; return (r >> 8) % m; endfunction
  function automatic int np(input logic [7:0] c);
    case (c) 8'h10, 8'h12, 8'h13, 8'h14, 8'h20, 8'h21, 8'h22, 8'h30, 8'h31, 8'h32, 8'h33: return 1;
      8'h16, 8'h18: return 16; 8'h17, 8'h19: return 12; 8'h1A: return 9; 8'h1B, 8'h1C: return 3; 8'h34: return 32; default: return 0; endcase
  endfunction
  localparam logic [7:0] CMD [20] = '{8'h10, 8'h11, 8'h12, 8'h13, 8'h14, 8'h15, 8'h15, 8'h17, 8'h19, 8'h1B, 8'h1C, 8'h20, 8'h21, 8'h22, 8'h30, 8'h31, 8'h00, 8'h15, 8'h11, 8'h34};
  task automatic add(input int k, input int g, input logic [11:0] a, input logic [31:0] d, input int t = 0);
    it_k[n_it] = k; it_g[n_it] = g; it_a[n_it] = a[11:2]; it_d[n_it] = d; it_t[n_it] = t; n_it++;
  endtask
  function automatic int gp(); case (rnd(8)) 0: return 4 + int'(rnd(30)); 1: return 5; default: return 4; endcase endfunction
  int t0;
  initial begin
    while (n_it < N) begin
      case (rnd(12))
        0: begin                                                         // a command port: its words one by one
          automatic logic [7:0] c = CMD[rnd(20)]; automatic int n = np(c);
          if (c != 0) for (int i = 0; i < (n == 0 ? 1 : n); i++) add(K_DX, gp(), 12'h400 + {2'b00, c, 2'b00}, rnd(32'h7FFFFFFF));
        end
        1: add(K_RD, 0, 0, 0);
        2: add(K_WAIT, 0, 0, rnd(4) == 0 ? 3000 : rnd(60));
        3: if (rnd(10) == 0) begin                                       // the engine off: its words are dropped
          add(K_GEN, 0, 0, 0); for (int i = 0; i < 3; i++) add(K_DX, gp(), 12'h400, 32'h15151515); add(K_GEN, 0, 0, 1);
        end
        default: begin                                                   // a packed word of 0-4 commands and all their parameters
          automatic logic [31:0] w = 0; automatic int n = int'(rnd(5)), p = 0;
          for (int i = 0; i < n; i++) begin w[8*i +: 8] = CMD[rnd(20)]; p += np(w[8*i +: 8]); end
          add(K_DX, gp(), 12'h400 + 12'(4 * rnd(16)), w);
          for (int i = 0; i < p; i++) add(K_DX, gp(), 12'h400 + 12'(4 * rnd(16)), rnd(32'h7FFFFFFF));
        end
      endcase
    end
    for (int k = 1; k <= 4; k++) begin                                   // the timed streams, the engine idle before each
      add(K_WAIT, 0, 0, 12000);
      for (int i = 0; i < 40; i++) add(K_DX, 4, 12'h400, k == 1 ? 32'h15 : k == 2 ? 32'h1515 : k == 3 ? 32'h151515 : 32'h15151515, k);
    end
    repeat (20) @(posedge clk); rst <= 0; repeat (20) @(posedge clk); go <= 1;
    fork
      wait (f0 && f1 && f2);
      begin repeat (20000000) @(posedge clk); $display("GX_PORT ERROR: hang at item %0d %0d %0d of %0d", d0.i, d1.i, d2.i, n_it); $finish; end
    join_any
    repeat (12000) @(posedge clk);
    begin
      automatic int bad = 0;
      if (d0.ent.size() != d2.ent.size()) bad++;
      for (int i = 0; i < d0.ent.size() && i < d2.ent.size(); i++) if (d0.ent[i] !== d2.ent[i]) begin
        if (bad < 3) $display("GX_PORT entry %0d: %h, off %h", i, d2.ent[i], d0.ent[i]); bad++;
      end
      $display("GX_PORT items %0d entries off %0d on %0d different %0d; clocks where old and off differ %0d", n_it, d0.ent.size(), d2.ent.size(), bad, ndiff);
      for (int k = 0; k < 4; k++) begin
        automatic real o = real'(d1.tacc[40*k + 39] - d1.tacc[40*k + 7]) / 64.0, n = real'(d2.tacc[40*k + 39] - d2.tacc[40*k + 7]) / 64.0;
        $display("GX_PORT %0d entries a word: system cycles a word off %.2f on %.2f DS %0d.00%s", k + 1, o, n, k + 2, n < real'(k + 2) - 0.02 ? "  FASTER THAN THE DS" : "");
      end
      $display("GX_PORT words held in the floor's last clock, after 0-4 entries: %0d %0d %0d %0d %0d", d2.fl_last[0], d2.fl_last[1], d2.fl_last[2], d2.fl_last[3], d2.fl_last[4]);
      $display("GX_PORT words sooner than the DS: %0d", d2.fast); if (d2.fast != 0) bad++;
      if (OLD_ON) $display("GX_PORT GX_GLD: %0d clocks with other contents in the empty g_*", nidle);
      if (bad != 0 || ndiff != 0) $display("GX_PORT ERROR"); else $display("GX_PORT data ok");
    end
    $finish;
  end
  int ndiff = 0;
  int nidle = 0;                                                         // clocks where g_* is empty and its contents differ: GX_GLD at work
  always @(posedge clk) if (!rst && (OLD_ON ? t0a !== t2a : s0 !== s1)) begin
    if (ndiff < 3) $display("GX_PORT clock %0t: old %h %s %h", $time, OLD_ON ? t0a : 320'(s0), OLD_ON ? "on" : "off", OLD_ON ? t2a : 320'(s1)); ndiff++; end
  always @(posedge clk) if (!rst && OLD_ON && s0 !== s2) nidle++;
endmodule
