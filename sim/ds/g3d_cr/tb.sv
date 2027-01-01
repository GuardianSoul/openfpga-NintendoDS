// sim/ds/g3d_cr: nds_gpu3d's CR_RAM (the alpha test, clear, fog color and fog offset registers as words of the table RAM) against
// the registers. Two copies of the unit take the same random CPU accesses to 0x300-0x3FF (all byte enables, reads between them), the
// same DISP3DCNT and the same VBlanks (some with the 3D off). In every clock: the port's answers are the same. After each copy, to the
// next VBlank: what the frame gets (r_*) and the raster's three tables (as written over tbl_*) are the same, but for a write that came
// in the copy itself (WINDOW 1 has those frames too: the unit's own check says which registers may differ, and the frame after must be
// the same again).
`timescale 1ns/1ps
module tb_g3d_cr;
  parameter int FRAMES = 3000; parameter bit IOCR = 1'b1;
  int seed = 1, WINDOW = 0;                              // +SEED=n, +WINDOW=1
  logic clk = 0, clk_2x = 0, rst = 1, tick = 0;
  always #3.75 clk_2x = !clk_2x;
  always @(posedge clk_2x) clk = !clk;
  always_ff @(posedge clk) tick <= !tick;
  logic vb = 0, io_req = 0, io_we = 0, gen = 1, ren = 1;
  logic [3:0]  be = 0; logic [11:2] a = 0; logic [31:0] wd = 0; logic [15:0] dc = 0;
  logic        ack0, ack1; logic [31:0] rd0, rd1;
  `define CRP .clk, .clk_2x, .rst, .tick, .ss_gxpage(7'd0), .fill(1'b0), .geom_en(gen), .rend_en(ren), .vblank(vb), .line215(1'b0), .sw_close(1'b0), .sw_lim(1'b0), \
      .disp3dcnt(dc), .io_req, .io_cr(io_req && a[11:5] == 7'b0011010), .io_we, .io_be(be), .io_addr(a), .io_wdata(wd), .dx_valid(1'b0)
  nds_gpu3d #(.IO_CR(IOCR), .CR_RAM(1'b0)) o (`CRP, .io_ack(ack0), .io_rdata(rd0));
  nds_gpu3d #(.IO_CR(IOCR), .CR_RAM(1'b1)) n (`CRP, .io_ack(ack1), .io_rdata(rd1));

  int unsigned r = 0;
  function automatic int unsigned rnd(input int unsigned m); r = r * 1664525 + 1013904223; return (r >> 8) % m; endfunction
  function automatic logic [31:0] r32(); r = r * 1664525 + 1013904223; return {r[23:8], 16'd0} | (rnd(65536) & 32'hFFFF); endfunction

  // the raster's tables as each copy writes them (the edge table has 8 entries: tbl_addr's low bits)
  logic [14:0] to [3][32], tn [3][32];
  initial foreach (to[i, j]) begin to[i][j] = '0; tn[i][j] = '0; end
  always_ff @(posedge clk) begin
    if (o.tbl_we) to[o.tbl_sel == 2'd1 ? 1 : o.tbl_sel == 2'd2 ? 2 : 0][o.tbl_addr] <= o.tbl_data;
    if (n.tbl_we) tn[n.tbl_sel == 2'd1 ? 1 : n.tbl_sel == 2'd2 ? 2 : 0][n.tbl_addr] <= n.tbl_data;
  end
  int since = 0, bad_io = 0, bad_r = 0, bad_t = 0, cmp = 0, latched = 0, winw = 0, wdiff = 0;
  logic dirty = 1;                                       // a write came during the last copy (or none has been made yet)
  wire [119:0] ro = {o.r_dispcnt, o.r_alpharef, o.r_clear_attr1, o.r_clear_depth, o.r_clear_off, o.r_fog_color, o.r_fog_offset};
  wire [119:0] rn = {n.r_dispcnt, n.r_alpharef, n.r_clear_attr1, n.r_clear_depth, n.r_clear_off, n.r_fog_color, n.r_fog_offset};
  localparam int COPY = 125;                             // clocks from the VBlank to the last table word, both copies
  logic booted = 0;
  always_ff @(posedge clk) if (!rst) begin
    if (ack0 !== ack1 || ack0 && rd0 !== rd1) begin bad_io++; if (bad_io < 4) $display("G3D_CR io: %b %h, %b %h", ack0, rd0, ack1, rd1); end
    since <= vb && gen && ren ? 0 : since + 1;
    if (vb && gen && ren) begin dirty <= !booted || io_req && io_we; if (booted) latched++; end
    else if (since < COPY && io_req && io_we) begin dirty <= 1'b1; winw++; end
    if (since == COPY) begin
      automatic logic df = to != tn;
      if (dirty) begin if (ro !== rn || df) wdiff++; end
      else begin
        cmp++;
        if (ro !== rn) begin bad_r++; if (bad_r < 4) $display("G3D_CR frame %0d: the registers give %h, the RAM %h", latched, ro, rn); end
        if (df) begin bad_t++; if (bad_t < 4) $display("G3D_CR frame %0d: the tables differ", latched); end
      end
    end
    if (since > COPY && !dirty && ro !== rn) begin bad_r++; if (bad_r < 4) $display("G3D_CR frame %0d: r_* moved after the copy: %h, %h", latched, ro, rn); end
  end

  task automatic acc(input logic we, input logic [11:0] ad, input logic [31:0] d, input logic [3:0] b);
    @(posedge clk); io_req <= 1'b1; io_we <= we; a <= ad[11:2]; wd <= d; be <= b;
    @(posedge clk); io_req <= 1'b0;
    if (rnd(3) == 0) begin a <= 10'(rnd(1024)); wd <= r32(); be <= 4'(rnd(16)); io_we <= rnd(2) != 0; end   // (the bus goes on)
    while (!ack0) @(posedge clk);
  endtask
  function automatic logic [11:0] radr();
    case (rnd(6)) 0, 1, 2: return 12'h340 + 12'(4 * rnd(8)); 3: return 12'h330 + 12'(4 * rnd(4)); default: return 12'h360 + 12'(4 * rnd(24)); endcase
  endfunction
  function automatic logic [3:0] rbe();
    case (rnd(5)) 0: return 4'b0011; 1: return 4'b1100; 2: return 4'b0001 << rnd(4); default: return 4'hF; endcase
  endfunction
  initial begin
    void'($value$plusargs("SEED=%d", seed)); void'($value$plusargs("WINDOW=%d", WINDOW)); r = 32'(seed) * 2654435761;
    repeat (20) @(posedge clk); rst <= 0; repeat (20) @(posedge clk);
    for (int i = 0; i < 64; i++) acc(1'b1, 12'h300 + 12'(4 * i), 32'd0, 4'hF);       // (the boot ROM clears them)
    booted <= 1'b1;
    for (int f = 0; f < FRAMES; f++) begin
      for (int i = rnd(40); i > 0; i--) begin
        if (rnd(8) == 0) acc(1'b0, 12'h320 + 12'(4 * rnd(40)), r32(), 4'hF);
        else acc(1'b1, radr(), r32(), rbe());
        repeat (rnd(4)) @(posedge clk);
      end
      @(posedge clk); dc <= 16'(r32()); gen <= rnd(12) != 0; ren <= rnd(12) != 0;
      repeat (rnd(3)) @(posedge clk);
      vb <= 1'b1; @(posedge clk); vb <= 1'b0; dc <= rnd(2) != 0 ? dc : 16'(r32());
      if (WINDOW != 0 && rnd(2) == 0) begin
        repeat (rnd(20)) @(posedge clk);
        for (int i = 1 + rnd(3); i > 0; i--) acc(1'b1, radr(), r32(), rbe());
      end else repeat (COPY + 5) @(posedge clk);
      repeat (COPY + 5 + rnd(40)) @(posedge clk);
    end
    $display("G3D_CR %s: %0d copies, %0d compared; differences: answers %0d, registers %0d, tables %0d; %0d writes inside a copy, %0d copies differ by them",
             bad_io + bad_r + bad_t == 0 && cmp > FRAMES / 4 ? "PASS" : "FAIL", latched, cmp, bad_io, bad_r, bad_t, winw, wdiff);
    $finish;
  end
endmodule
