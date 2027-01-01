// sys_dma NXT, P7F and HBN (docs/results/dma-rules-20261231). First fixed cases with the DS's rows (R433, R432): the clocks between two channels,
// the order of both CPUs' DMAs in main RAM. Then random ones against a model: all eight channels, every start mode, address controls, sizes,
// counts, repeats, breaks, memory and register-port waits, CNT rewrites; each unit's addresses, each end's interrupt, each start's pulse and who may go.
module tb_dma_rules #(parameter integer NXT = 0, parameter integer P7F = 0, parameter integer HBN = 0, parameter integer OPN = 0, parameter integer STEPS = 60000);
  logic clk = 0, rst = 1; always #5 clk = !clk; int cyc = 0; always @(posedge clk) cyc <= cyc + 1;
  logic cnt_we = 0, cpu = 0; logic [1:0] ch = 0; logic [31:0] wd = 0; wire [7:0] en, run; wire [4:0] ra; logic [63:0] rf [32], rq; logic gnt = 1;
  always @(posedge clk) begin rq <= gnt || cnt_we ? rf[ra] : {2{32'hDEAD_BEEF}}; if (cnt_we) rf[{cpu, 2'b01, ch}][31:0] <= wd; end    // (no grant: the port reads something else)
  logic [7:1] t9 = 0; logic [3:1] t7 = 0; logic now = 0, prio7 = 0;
  wire m_req, m_we, m_cpu, m_s32, m_unit, m_pair; wire [31:0] m_addr, m_dst, m_wdata; logic ack = 0; wire [1:0] busy; wire [3:0] irq9, irq7;
  sys_dma #(.FAST(1), .FILL1(1), .UALL(1), .PAIR(1), .RDL(1), .RST(1), .CLR(1), .NXT(NXT != 0), .P7F(P7F != 0), .HBN(HBN != 0), .OPN(OPN)) u (.clk, .rst, .cnt_we, .cpu, .ch, .be(4'hF), .wdata(wd), .en_q(en),
    .reg_gnt(gnt && !cnt_we), .reg_raddr(ra), .reg_rd(rq), .trig9(t9), .hb_wait(1'b0), .trig9_hbm(1'b0), .trig9_now(now), .prio7, .gx_low(1'b0), .stop9(7'd0), .trig7(t7),
    .m_req, .m_we, .m_cpu, .m_size32(m_s32), .m_addr, .m_src(), .m_unit, .m_dst, .m_sfix(), .m_pair, .m_ln(), .m_more(), .m_wdata, .m_ack(ack), .m_rdata(32'd0),
    .busy, .hb_run(), .irq9, .irq7, .dbg_run(run), .lat_lost());
  int w = 0, lat = 2; bit rnd = 0;
  always @(posedge clk) begin ack <= m_req && !ack && w >= lat; w <= !m_req || ack ? 0 : w + 1; if (ack && rnd) lat <= $urandom_range(0, 6); if (rnd) gnt <= $urandom_range(0, 3) != 0; else gnt <= 1; end

  // ---- the model: a channel's addresses, rest and settings
  logic [27:0] s [8], d [8]; int rem [8], since [8]; logic [31:0] cn [8]; bit on [8]; logic [2:0] md [8]; bit mm [8], cl [8], hw [8];
  int bad = 0, units = 0, ends = 0, irqs = 0, brk = 0, two7 = 0, nnow = 0, nheld = 0, nblk = 0, gap = 0, last_k = -1, last_a = 0; logic [7:0] rq1 = 0, irq_due = 0; bit rd_done = 0;
  int u_t [1024], u_k [1024], n = 0; bit newu = 1;
  function automatic void err(string t, int k); bad++; if (bad < 12) $display("MISMATCH %s, channel %0d at %0t", t, k, $time); endfunction
  function automatic logic [27:0] st(input logic [27:0] a, input logic [1:0] c, input bit w32); int z; z = w32 ? 4 : 2; return c == 1 ? a - 28'(z) : c == 2 ? a : a + 28'(z); endfunction
  function automatic bit goes_first(int a, int b);      // a's units go before b's
    if (a / 4 == b / 4) return a < b;
    if (P7F != 0 && mm[a] && mm[b]) return prio7 ? a >= 4 : a < 4;
    return a < 4;
  endfunction
  function automatic bit head(int j);       // the first of its CPU's that wait (the CPUs' channels meet through it)
    for (int i = j & 4; i < j; i++) if (run[i]) return 0; return 1;
  endfunction
  function automatic int who(); // the channel of the request, by its addresses
    for (int i = 0; i < 8; i++) if (on[i] && (i >= 4) == m_cpu && (m_we ? m_addr[27:0] == d[i] : m_addr[27:0] == s[i] && (!m_unit || m_dst[27:0] == d[i]))) return i; return -1;
  endfunction
  function automatic void unit_end(int k);
    bit z; z = cn[k][26];
    for (int j = 0; j < (m_pair ? 2 : 1); j++) begin s[k] = st(s[k], cn[k][24:23] == 3 ? 2'd0 : cn[k][24:23], z); d[k] = st(d[k], cn[k][22:21] == 3 ? 2'd0 : cn[k][22:21], z); rem[k]--; units++; end
    if (rem[k] < 0) err("a unit too many", k);
    if (rem[k] <= 0) begin on[k] = 0; ends++; if (cn[k][30]) irq_due[k] = 1; end
  endfunction
  int redo = 0; bit fresh[8];               // a run that has not begun its first unit
  int cur = -1, p_t = 0;      // p_t: when bit 15 last changed
  always @(posedge clk) if (!rst) begin
    for (int i = 0; i < 8; i++) since[i] = run[i] ? since[i] + 1 : 0;
    if (m_req && newu) begin          // a unit begins
      cur = who(); if (cur < 0) err("a request no channel asked for", m_cpu ? 4 : 0);
      else begin
        if (n < 1024) begin u_t[n] = cyc; u_k[n] = cur; n++; end
        for (int j = 0; j < 8; j++) if (rnd && j != cur && on[j] && (j / 4 == cur / 4 || head(j)) && goes_first(j, cur) && since[j] > (last_k == cur ? cyc - last_a + 1 : 30 + OPN) && (j / 4 == cur / 4 || cyc - p_t > 30 + OPN)) begin err("a channel that goes first was passed over", j); if (bad < 12) $display("         by %0d after %0d (%0d clocks after its unit), running %b, waiting for %0d clocks, in main RAM %b %b, bit 15 = %0d for %0d clocks", cur, last_k, cyc - last_a, run, since[j], mm[j], mm[cur], prio7, cyc - p_t); end
        if (last_k >= 0 && last_k != cur && on[last_k]) brk++;
        if (last_k == cur && !fresh[cur] && cyc - last_a > 2 && cyc - p_t > 30) begin       // (another one started in the clocks of the decision may change it: time only)
          bit x; x = 0; for (int j = 0; j < 8; j++) if (j != cur && run[j] && since[j] <= cyc - last_a + 1) x = 1;
          if (x) redo++; else err("broken off for no other channel", cur); end
        fresh[cur] = 0;
      end
      newu = 0;
    end
    if (m_req && ack && cur >= 0) begin
      if (m_s32 != (cn[cur][26] || m_pair)) err("the size", cur);
      if (m_unit) begin if (m_addr[27:0] != s[cur] || m_dst[27:0] != d[cur]) err("the addresses", cur); end
      else if (!m_we) begin if (m_addr[27:0] != s[cur]) err("the source", cur); end
      else if (m_addr[27:0] != d[cur]) err("the destination", cur);
      if (m_unit || m_we) begin last_k = cur; last_a = cyc; unit_end(cur); newu = 1; end
    end
    // an end's interrupt: the channel's own, once, within a few clocks
    for (int i = 0; i < 8; i++) if ({irq7, irq9} >> i & 1) begin irqs++; if (!irq_due[i]) err("an interrupt nobody asked for", i); irq_due[i] = 0; end
  end
  // ---- the starts: which pulse starts which channel
  logic [7:0] ex, run_p, imm = 0;           // imm: started by its own CNT write
  always @(posedge clk) if (!rst) begin
    bit low; low = 0; ex = 0;
    for (int i = 0; i < 8; i++) begin
      bit h; h = HBN != 0 && i < 4 && md[i] == 2 && cl[i];
      if (i >= 4) ex[i] = en[i] && md[i][1:0] == 1 && t7[1];
      else if (md[i] == 1) ex[i] = en[i] && t9[1];
      else if (md[i] == 2) begin
        ex[i] = en[i] && (h ? now && !low || t9[2] && hw[i] : t9[2]);
        if (h && en[i] && now) begin if (low) nblk++; else nnow++; end
        if (ex[i] && t9[2] && !(h && now && !low)) nheld++;
        if (h) begin if (now) hw[i] = en[i] && low; else if (t9[2]) hw[i] = 0; end
        if (en[i] && !cl[i]) low = 1;
      end
    end
    run_p = run; #1;
    for (int i = 0; i < 8; i++) if (!run_p[i] && !(imm[i])) begin
      if (run[i] !== ex[i]) begin bad++; if (bad < 12) $display("MISMATCH start of channel %0d at %0t: %b for %b (mode %0d, at the HBlank %b)", i, $time, run[i], ex[i], md[i], cl[i]); end
      if (run[i]) begin on[i] = 1; begin_run(i); end
    end
    imm = 0;
  end
  function automatic void begin_run(int k);
    int m; logic [63:0] a; fresh[k] = 1; cn[k] = rf[{1'(k >> 2), 2'b01, 2'(k)}][31:0]; m = k < 4 ? 'h1FFFFF : k == 7 ? 'hFFFF : 'h3FFF; a = rf[{1'(k >> 2), 2'b00, 2'(k)}];
    rem[k] = int'(cn[k][20:0]) & m; if (rem[k] == 0) rem[k] = m + 1;
    if (cn[k][24:23] == 3) s[k] = a[27:0]; if (cn[k][22:21] == 3) d[k] = a[59:32];
  endfunction
  task automatic cw(input int k, input logic [31:0] v);        // one CNT write: two clocks (the fabric holds the request's address in the second)
    bit fr; cpu = 1'(k >> 2); ch = 2'(k); wd = v; fr = v[31] && !en[k]; cnt_we = 1;
    if (fr) begin s[k] = rf[{cpu, 2'b00, ch}][27:0]; d[k] = rf[{cpu, 2'b00, ch}][59:32]; end
    if (fr && (cpu ? v[29:28] == 0 : v[29:27] == 0)) imm[k] = 1;
    @(posedge clk); #2;
    if (fr) begin
      md[k] = cpu ? {1'b0, v[29:28]} : v[29:27]; mm[k] = s[k][27:24] == 2 || d[k][27:24] == 2; cl[k] = (d[k][27:24] == 2 || d[k][27:24] == 3) && s[k][27:24] != 6; hw[k] = 0;
      if (cpu ? v[29:28] == 0 : v[29:27] == 0) begin on[k] = 1; begin_run(k); since[k] = 0; end
    end
    @(negedge clk); cnt_we = 0; @(negedge clk);
  endtask
  task automatic arm(int k, logic [31:0] src, logic [31:0] dst, logic [31:0] c); rf[{1'(k >> 2), 2'b00, 2'(k)}] = {dst, src}; cw(k, 0); cw(k, c); endtask
  task automatic go(input bit v9, input bit v7, input int len); n = 0; t9[1] = v9; t7[1] = v7; @(negedge clk); t9 = 0; t7 = 0; repeat (len) @(negedge clk); endtask
  task automatic quiet(); int g; g = 0; while ((busy != 0 || m_req) && g < 60000) begin g++; @(negedge clk); end repeat (4) @(negedge clk); if (g >= 60000) err("a DMA that never ends", 0); endtask
  function automatic string ord(); string o; int c; o = ""; c = 0; for (int i = 0; i < n; i++) begin c++; if (i == n - 1 || (u_k[i+1] >= 4) != (u_k[i] >= 4)) begin if (o.len() == 0) o = $sformatf("%0d*%0d", u_k[i] >= 4 ? 7 : 9, c); else o = $sformatf("%s %0d*%0d", o, u_k[i] >= 4 ? 7 : 9, c); c = 0; end end return o; endfunction
  task automatic want(string what, string got, string w); if (got == w) $display("ROW %-64s %s", what, got); else begin bad++; $display("ROW %-64s %s   WANTED %s", what, got, w); end endtask
  localparam logic [31:0] V9 = 32'h8C00_0000, V7 = 32'h9400_0000;     // at VBlank, 32-bit
  initial begin
    for (int i = 0; i < 32; i++) rf[i] = 0; for (int i = 0; i < 8; i++) begin on[i] = 0; md[i] = 0; mm[i] = 0; cl[i] = 0; hw[i] = 0; since[i] = 0; rem[i] = 0; s[i] = 0; d[i] = 0; cn[i] = 0; end
    repeat (4) @(negedge clk); rst = 0; repeat (4) @(negedge clk);
    // the clocks from one channel's last unit to the next one's first, beside those within a channel
    for (int r = 0; r < 2; r++) begin
      for (int i = 0; i < 4; i++) arm(i, 32'h0200_0000 + (i << 16), 32'h0600_0000 + (i << 16), V9 | (r != 0 ? 32'h0060_0000 : 0) | 4);
      go(1, 0, 200); want(r != 0 ? "clocks between two channels, the destination reloaded" : "clocks between two channels", $sformatf("%0d", u_t[4] - u_t[3] - (u_t[3] - u_t[2])), $sformatf("%0d", OPN + (NXT != 0 ? (r != 0 ? 3 : 2) : 6)));
    end
    arm(0, 32'h0200_0000, 32'h0600_0000, V9 | 4); begin int t; t = cyc; go(1, 0, 60); want("clocks from the VBlank to a lone DMA's first unit", $sformatf("%0d", u_t[0] - t), $sformatf("%0d", 6 + OPN)); end
    // (OPN: only out of main RAM, and only into palette, VRAM or OAM)
    arm(0, 32'h0200_0000, 32'h0400_0400, V9 | 4); begin int t; t = cyc; go(1, 0, 60); want("the same into the GX FIFO", $sformatf("%0d", u_t[0] - t), "6"); end
    arm(0, 32'h0600_0000, 32'h0500_0000, V9 | 4); begin int t; t = cyc; go(1, 0, 60); want("the same from VRAM into the palette", $sformatf("%0d", u_t[0] - t), "6"); end
    // both CPUs at one VBlank, the DS's rows: ARM9 16 units, ARM7 16 units
    for (int p = 0; p < 2; p++) begin prio7 = 1'(p);
      arm(0, 32'h0400_0100, 32'h0230_0000, V9 | 16); arm(4, 32'h0400_0100, 32'h0238_0000, V7 | 16);
      go(1, 1, 700); want($sformatf("one VBlank, both into main RAM, bit 15 = %0d", p), ord(), P7F == 0 ? "9*16 7*16" : p != 0 ? "7*16 9*16" : "7*1 9*16 7*15");
      arm(0, 32'h0400_0100, 32'h0600_0000, V9 | 16); arm(4, 32'h0400_0100, 32'h0238_0000, V7 | 16);
      go(1, 1, 700); want($sformatf("one VBlank, the ARM9's not in main RAM, bit 15 = %0d", p), ord(), "9*16 7*16");
      // the other CPU's starts while one runs: R432, at the next unit
      arm(0, 32'h0400_0100, 32'h0230_0000, V9 | 16); arm(4, 32'h0400_0100, 32'h0238_0000, V7 | 16);
      n = 0; t9[1] = 1; @(negedge clk); t9 = 0; repeat (22) @(negedge clk); t7[1] = 1; @(negedge clk); t7 = 0; repeat (700) @(negedge clk);
      begin string o; o = ord(); if (P7F != 0 && p != 0) want("the ARM7's 23 clocks after the ARM9's, bit 15 = 1", o == "9*16 7*16" ? o : "in between", "in between"); else want("the ARM7's 23 clocks after the ARM9's", o, "9*16 7*16"); end
      arm(0, 32'h0400_0100, 32'h0230_0000, V9 | 16); arm(4, 32'h0400_0100, 32'h0238_0000, V7 | 16);
      n = 0; t7[1] = 1; @(negedge clk); t7 = 0; repeat (22) @(negedge clk); t9[1] = 1; @(negedge clk); t9 = 0; repeat (700) @(negedge clk);
      begin string o; o = ord(); if (P7F != 0 && p != 0) want("the ARM9's 23 clocks after the ARM7's, bit 15 = 1", o, "7*16 9*16"); else want("the ARM9's 23 clocks after the ARM7's", o == "7*16 9*16" ? o : "in between", "in between"); end
      // two channels of the ARM9 and one of the ARM7's, bit 15 = 0: no unit of the ARM7's between the ARM9's channels
      arm(0, 32'h0400_0100, 32'h0230_0000, V9 | 4); arm(1, 32'h0400_0100, 32'h0231_0000, V9 | 4); arm(4, 32'h0400_0100, 32'h0238_0000, V7 | 4);
      go(1, 1, 400); want($sformatf("two of the ARM9's and one of the ARM7's, bit 15 = %0d", p), ord(), P7F == 0 ? "9*8 7*4" : p != 0 ? "7*4 9*8" : "7*1 9*8 7*3");
    end
    if (bad != 0) $display("(rows off: %0d)", bad);
    // ---- random
    rnd = 1; for (int i = 0; i < 8; i++) cw(i, 0); quiet();
    for (int t = 0; t < STEPS; t++) begin
      int r, k; r = $urandom_range(0, 19); k = $urandom_range(0, 7);
      if (r < 7 && !on[k]) begin
        logic [31:0] v; logic [3:0] ra4, rb4; bit z;
        ra4 = 4'($urandom_range(2, 7)); if (ra4 == 4) ra4 = 2; rb4 = 4'($urandom_range(2, 7)); if (rb4 == 4) rb4 = 2; if (k >= 4) begin if (ra4 > 3 && ra4 != 6) ra4 = 2; if (rb4 > 3 && rb4 != 6) rb4 = 2; end
        z = $urandom_range(0, 1) == 1;
        v = {1'b1, 1'($urandom), 3'd0, z, 1'($urandom), 2'($urandom_range(0, 2)), 2'($urandom_range(0, 3)), 21'($urandom_range(1, 12))};
        if (k < 4) v[29:27] = 3'($urandom_range(0, 2)); else v[29:27] = {2'($urandom_range(0, 1)), 1'b0};
        if (en[k]) cw(k, 0);
        if (v[29:27] == 0) v[25] = 0;                                                       // (an immediate one doesn't repeat)
        // each channel's own addresses, so that a request names its channel
        rf[{1'(k >> 2), 2'b00, 2'(k)}] = {4'd0, rb4, 1'b1, 3'(k), 8'($urandom), 10'($urandom), 2'b00, 4'd0, ra4, 1'b0, 3'(k), 8'($urandom), 10'($urandom), 2'b00};
        cw(k, v);
      end else if (r == 7 && en[k] && !on[k]) cw(k, 0);
      else if (r == 8 && P7F != 0) begin prio7 = !prio7; p_t = cyc; end
      else begin
        int q; q = $urandom_range(0, 9);
        @(negedge clk); if (q < 2) t9[1] = 1; if (q == 1 || q == 2) t7[1] = 1; if (q >= 3 && q < 6) now = 1; if (q >= 5 && q < 8) t9[2] = 1;
        @(negedge clk); t9 = 0; t7 = 0; now = 0; repeat ($urandom_range(0, 40)) @(negedge clk);
      end
    end
    quiet(); repeat (20) @(negedge clk); if (irq_due != 0) err("an interrupt missing", 0);
    for (int i = 0; i < 8; i++) if (on[i]) err("a DMA not run", i);
    $display("CHECK %0d units, %0d ends, %0d interrupts, %0d breaks; HBlank starts %0d at once, %0d held, %0d behind a lower channel; %0d decisions undone; errors %0d", units, ends, irqs, brk, nnow, nheld, nblk, redo, bad);
    if (units < 20000 || brk < 100 || (HBN != 0 && (nnow < 300 || nblk < 100))) begin $display("NOT EXERCISED"); bad++; end
    if (bad == 0) $display("DMA_RULES PASS"); else $display("DMA_RULES FAIL"); $finish;
  end
  initial #400ms begin $display("MISMATCH timeout"); $display("DMA_RULES FAIL"); $finish; end
endmodule
