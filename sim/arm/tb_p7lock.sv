// nds_arm7_port in lockstep with an earlier revision (nds_arm7_port_ref, sim/arm/tools/p7lock_test.sh), and a data
// scoreboard. One CPU-like request stream (fetch and data requests replayed until answered, sometimes dropped, random
// idle clocks; addresses with locality over ARM7 WRAM, shared WRAM, BIOS7, the boot ROM and the fabric), an SRAM with
// random latency, a fabric with random latency, and writes by others into SRAM words the port caches (inv).
//   LOCK = 1: both ports get the same inputs (answered to the reference's requests); every output must be the same
//             every clock (the default IW = DW = 1 against the revision before).
//   always:   every answered fetch and load of the new port must return the word the CPU should see (its own stores
//             at their acceptance, others' writes; a word others wrote in the last 16 clocks may still show its old
//             value). Others write only a band the CPU does not store to, so no ordering between the two is needed.
//   SR = 1 (LOCK 0): the port's SRAM side is the real nds_fr_arb (HS) and nds_sram, on a chip model that drives a half
//             only after its address has been stable for 3 clocks (tb_sram's); others' writes and checked reads go
//             through the arbiter's fabric side (inv from the arbiter; a fabric read must see the ARM7's stores)
`timescale 1ns/1ps
module tb_p7lock;
  parameter int IL = 5, DL = 4, TPUMP = 0, LOCK = 1, IW = 1, XB = 0, ER = 0, SR = 0, HS = 0, ERD = 0, DW = 1, DPK = 0, ITD = 0, PH0 = 0, TDROP = 0, LDH = 0;
  logic clk = 0; always #1 clk = !clk;
  // clk2: 2 x clk, rising with every clk edge (nds_lcache PUMP's phase 0)
  logic clk2 = 1; always #0.5 clk2 = !clk2;
  logic rst = 1;
  int unsigned seed = 1;
  longint cycles = 2000000, n = 0, errors = 0, fetch_chk = 0, load_chk = 0, diffs = 0;
  int          bk = 0;                  // XB: burst words still due
  logic [17:2] bbase = 0;
  longint      bursts = 0;
  logic [1:0] wramcnt = 2'd3;

  function automatic logic [31:0] mix(input logic [31:0] x);
    logic [31:0] h;
    h = (x ^ seed) * 32'h9E3779B1; h ^= h >> 15; h *= 32'h85EBCA77; h ^= h >> 13; h *= 32'hC2B2AE3D; h ^= h >> 16;
    return h;
  endfunction
  logic [31:0] rnd;
  always_ff @(posedge clk) rnd <= mix(32'(n) ^ 32'h5bd1e995);
  function automatic logic [31:0] r(input int k); return mix(rnd ^ (32'(k) * 32'h27d4eb2f)); endfunction

  // ---- the SRAM (18-bit byte addresses as the port's x side) and the CPU's view of it
  logic [31:0] sram [0:65535];      // what the SRAM chip holds
  logic [31:0] view [0:65535];      // what the CPU must read: its stores at acceptance, others' writes
  logic [31:0] prev [0:65535];      // the word before others' last write
  longint      wat  [0:65535];
  logic [31:0] prev2 [0:65535];     // the word before prev (two stores to it inside the window: a read may still see the older)
  longint      wat2 [0:65535];      // the clock of others' last write
  initial for (int i = 0; i < 65536; i++) begin sram[i] = mix(32'(i) * 32'h01000193); view[i] = sram[i]; prev[i] = sram[i]; wat[i] = -100; prev2[i] = sram[i]; wat2[i] = -100; end
  function automatic logic [17:0] xa_of(input logic [31:0] a, input logic [1:0] wc);   // as the port's
    if (a[31:24] != 8'h03) return {4'b0110, a[13:0]};
    if (a[23] || wc == 2'd0) return {2'b00, a[15:0]};
    case (wc)
      2'd1: return {3'b010, 1'b0, a[13:0]};
      2'd2: return {3'b010, 1'b1, a[13:0]};
      default: return {3'b010, a[14:0]};
    endcase
  endfunction
  function automatic logic [31:0] fab(input logic [31:0] a); return mix({a[31:2], 2'b00} ^ 32'hA5A5_0000); endfunction
  function automatic logic [31:0] rom(input logic [10:0] a); return mix({21'h1F00, a} ); endfunction

  // ---- port outputs
  typedef struct packed {
    logic [31:0] i_rdata; logic i_ok; logic [31:0] d_rdata; logic d_ok;
    logic [10:0] ib_addr, db_addr; logic d_boot;
    logic x_req, x_we; logic [17:2] x_addr; logic [3:0] x_be; logic [31:0] x_wdata; logic x_stores; logic x_burst;
    logic f_req, f_we; logic [31:0] f_addr; logic [3:0] f_be; logic [31:0] f_wdata;
  } out_t;
  out_t a, b;
  // ---- inputs (one set for both)
  logic        i_req = 0, d_req = 0, d_we = 0;
  logic [31:0] i_addr = 0, d_addr = 0, d_wdata = 0;
  logic [3:0]  d_be = 0;
  logic [31:0] i_boot_q = 0, d_boot_q = 0, x_rdata = 0, f_rdata = 0;
  logic        x_done = 0, f_ack = 0, inv = 0;
  logic [17:2] inv_addr = 0;
  out_t m;                           // the outputs the environment answers (the reference's in LOCK, else the new port's)
  localparam bit OKM = PH0 != 0;
  int          inoise = 0;
  function automatic out_t om(input out_t o);
    out_t r = o;
    if (!o.i_ok) r.i_rdata = '0;
    if (!o.d_ok) r.d_rdata = '0;
    if (inoise != 0 && !i_req) r.ib_addr = '0;                 // (the boot ROM's word: read in an asked fetch only)
    if (!o.f_req) begin r.f_addr = '0; r.f_be = '0; end       // (the fabric reads them only with f_req)
    return r;
  endfunction
  assign m = LOCK ? a : b;

  generate if (LOCK) begin : g_ref
    nds_arm7_port_ref #(.IL(IL), .DL(DL), .TPUMP(TPUMP), .IW(IW), .XB(XB), .ER(ER), .XH(HS != 0), .ERD(ERD != 0), .DW(DW), .DPK(DPK != 0), .ITD(ITD != 0)) u_ref (.clk, .clk2, .rst, .wramcnt,
      .i_req, .i_addr, .i_rdata(a.i_rdata), .i_ok(a.i_ok), .d_req, .d_we, .d_be, .d_addr, .d_wdata, .d_rdata(a.d_rdata), .d_ok(a.d_ok),
      .ib_addr(a.ib_addr), .i_boot_q, .db_addr(a.db_addr), .d_boot(a.d_boot), .d_boot_q,
      .x_req(a.x_req), .x_we(a.x_we), .x_addr(a.x_addr), .x_be(a.x_be), .x_wdata(a.x_wdata), .x_stores(a.x_stores), .x_burst(a.x_burst), .x_done, .x_rdata,
      .inv, .inv_addr, .f_req(a.f_req), .f_we(a.f_we), .f_addr(a.f_addr), .f_be(a.f_be), .f_wdata(a.f_wdata), .f_ack, .f_rdata,
      .wr_mon(1'b0), .wr_addr(32'd0));
  end else begin : g_noref
    assign a = '0;
  end endgenerate
  // SR: the real arbiter and SRAM controller
  logic        sr_done, sr_last, sr_inv, a_done, o_done, sr_idle;
  logic [31:0] sr_rdata;
  logic [17:2] sr_inv_a;
  logic        o_req = 0, o_we = 0;                 // others (the fabric side): a write or a checked read
  logic [17:2] o_addr = 0;
  logic [31:0] o_wdata = 0;
  logic        fr_req, fr_we, fr_burst;
  logic [17:2] fr_addr;
  logic [3:0]  fr_be;
  logic [31:0] fr_wdata;
  logic [16:0] sram_a; wire [15:0] sram_dq; logic oe_n, we_n, ub_n, lb_n;
  longint      sr_acc = 0, o_reads = 0, o_writes = 0;
  generate if (SR) begin : g_sr
    nds_fr_arb #(.HS(HS != 0)) u_arb (.clk, .rst, .l_req(1'b0), .l_addr(16'd0), .l_wdata(32'd0), .l_done(),
      .a_req(b.x_req), .a_we(b.x_we), .a_addr(b.x_addr), .a_be(b.x_be), .a_wdata(b.x_wdata), .a_stores(b.x_stores), .a_burst(b.x_burst),
      .a_done, .f_req(o_req), .f_we(o_we), .f_addr(o_addr), .f_be(4'hF), .f_wdata(o_wdata), .f_done(o_done),
      .inv(sr_inv), .inv_addr(sr_inv_a), .fr_req, .fr_we, .fr_addr, .fr_be, .fr_wdata, .fr_done(sr_done), .fr_last(sr_last), .fr_burst);
    nds_sram u_sram (.clk, .rst, .req(fr_req), .burst(fr_burst), .we(fr_we), .addr(fr_addr), .be(fr_be), .wdata(fr_wdata),
      .done(sr_done), .last(sr_last), .rdata(sr_rdata), .sram_a, .sram_dq, .sram_oe_n(oe_n), .sram_we_n(we_n), .sram_ub_n(ub_n), .sram_lb_n(lb_n));
    assign sr_idle = u_sram.st == 0;
  end else begin : g_nosr
    assign sr_idle = 1'b0;
    assign a_done = 1'b0; assign o_done = 1'b0; assign sr_done = 1'b0; assign sr_last = 1'b0; assign sr_inv = 1'b0;
    assign sr_rdata = '0; assign sr_inv_a = '0; assign sram_a = '0; assign oe_n = 1'b1; assign we_n = 1'b1; assign ub_n = 1'b1; assign lb_n = 1'b1;
  end endgenerate
  // the chip (halves; the scoreboard's sram[] is not used under SR)
  logic [15:0] chip [0:131071];
  initial for (int i = 0; i < 65536; i++) begin chip[2*i] = sram[i][15:0]; chip[2*i+1] = sram[i][31:16]; end
  logic [16:0] pa = '1; int stable = 0;
  always @(posedge clk) begin stable <= (sram_a == pa) ? stable + 1 : 1; pa <= sram_a; end
  assign sram_dq = (SR && !oe_n && we_n) ? (stable >= 2 && sram_a == pa ? chip[sram_a] : 16'hDEAD) : 16'bz;
  logic we_q = 1;
  always @(posedge clk) begin                  // a write lands at WE#'s rising edge
    we_q <= we_n;
    if (!we_q && we_n) begin
      if (!lb_n) chip[sram_a][7:0] = sram_dq[7:0];
      if (!ub_n) chip[sram_a][15:8] = sram_dq[15:8];
    end
  end
  // +inoise: the new port sees a random fetch address in each clock that neither asks nor answers a fetch (arm7_ds TMX holds pc_f
  // through an interrupt's entry instead of stepping it back: nothing may depend on it there). +inoise=2: also in the answer's clock
  longint      noised = 0;
  logic [31:0] ia_rnd = 0;
  initial void'($value$plusargs("inoise=%d", inoise));
  logic        ireq_q = 0;
  always @(posedge clk) begin ia_rnd <= {8'h03, 24'($urandom)}; ireq_q <= i_req; if (inoise != 0 && !rst && ia_new !== i_addr) noised <= noised + 1; end
  wire  [31:0] ia_new = inoise != 0 && !i_req && (!ireq_q || inoise == 2) ? ia_rnd : i_addr;
  final if (inoise != 0) $display("p7lock: %0d clocks with another fetch address", noised);
  wire         p_done = SR ? a_done : x_done;
  wire  [31:0] p_rdata = SR ? sr_rdata : x_rdata;
  wire         p_inv = SR ? sr_inv : inv;
  wire  [17:2] p_inv_a = SR ? sr_inv_a : inv_addr;
  nds_arm7_port #(.IL(IL), .DL(DL), .TPUMP(TPUMP), .IW(IW), .XB(XB), .ER(ER), .XH(HS != 0), .ERD(ERD != 0), .DW(DW), .DPK(DPK != 0), .ITD(ITD != 0), .PH0(PH0 != 0), .TDROP(TDROP != 0), .LDH(LDH != 0)) u_new (.clk, .clk2, .rst, .wramcnt,
    .i_req, .i_addr(ia_new), .i_rdata(b.i_rdata), .i_ok(b.i_ok), .d_req, .d_we, .d_be, .d_addr, .d_wdata, .d_rdata(b.d_rdata), .d_ok(b.d_ok),
    .ib_addr(b.ib_addr), .i_boot_q, .db_addr(b.db_addr), .d_boot(b.d_boot), .d_boot_q,
    .x_req(b.x_req), .x_we(b.x_we), .x_addr(b.x_addr), .x_be(b.x_be), .x_wdata(b.x_wdata), .x_stores(b.x_stores), .x_burst(b.x_burst), .x_done(p_done), .x_rdata(p_rdata),
    .inv(p_inv), .inv_addr(p_inv_a), .f_req(b.f_req), .f_we(b.f_we), .f_addr(b.f_addr), .f_be(b.f_be), .f_wdata(b.f_wdata), .f_ack, .f_rdata,
    .wr_mon(1'b0), .wr_addr(32'd0));

  // ---- address streams: a hot set of lines that drifts, plus far jumps
  // regions: 0 ARM7 WRAM 0x0380xxxx, 1 the shared window 0x0300xxxx (mirrors per WRAMCNT), 2 BIOS7 (fetch only),
  // 3 boot ROM 0x8000-0x9FFF, 4 main RAM (fabric), 5 I/O (fabric)
  function automatic logic [31:0] place(input logic [31:0] h, input bit fetch);
    logic [2:0] k;
    logic [15:0] off;
    k = h[31:29];
    off = {h[15:6], 6'd0} & 16'hFFFC;
    if (k <= 3'd3 && h[28:27] == 2'd0) return {16'h0380, 2'b11, h[13:2], 2'b00};     // the band others write (without it no tag is ever cleared: found 2026-12-23)
    if (k <= 3'd3) return {16'h0380, 1'b0, h[14:13] == 2'd0 ? {2'b00, off[12:2]} : {h[14:13], h[12:2]}, 2'b00} & 32'hFFFF_FFFC;   // WRAM, mostly the low 8 KiB
    if (k == 3'd4) return {16'h0300, 1'b0, h[14:2], 2'b00};
    if (k == 3'd5) return fetch ? {18'd0, h[13:2], 2'b00} : {16'h0380, 1'b0, h[14:2], 2'b00};
    if (k == 3'd6) return fetch ? {19'h4, h[12:2], 2'b00} : {16'h0200, h[15:2], 2'b00};
    return fetch ? {16'h0200, h[15:2], 2'b00} : {24'h040001, h[7:2], 2'b00};
  endfunction
  logic [31:0] ipc = 32'h0380_0000;
  // +smc=N: N % of data accesses are stores into the fetch line's set under another tag (bits 11:10 flipped: another
  // way of a 4-way 4 KB fetch cache), code written while that set may be filling (IW 4's set check)
  // +nodrop: a refused load is asked again until it is answered, as arm7_ds does (else one in 1,024 is dropped), and a byte's or
  // halfword's address has its low bits
  bit          nodrop = 0;
  int          smc = 0;
  int          othr = 12;           // SR: others' accesses start when r(2)[7:0] < othr (+othr=N; 256: every free clock)
  logic        i_out = 0, d_out = 0;             // a request went out in the last ph 0 clock
  logic        ph = 0;
  logic [31:0] d_hot = 32'h0380_1000;
  // others write only WRAM 0x0380_C000-0x0380_FFFF (the CPU never stores there)
  function automatic bit others_band(input logic [17:2] w); return w[17:16] == 2'b00 && w[15:14] == 2'b11; endfunction

  // the environment's state
  int          xl = 0, fl = 0;                    // clocks left for the SRAM / fabric answer
  logic        xbusy = 0, fbusy = 0;
  always_ff @(posedge clk) begin
    n <= n + 1;
    if (n == 8) rst <= 1'b0;
    // boot ROM: answered the next clock
    i_boot_q <= rom(m.ib_addr); d_boot_q <= rom(m.db_addr);
    // SRAM: x_req held until x_done (a pulse), random latency
    x_done <= 1'b0;
    if (SR) begin
      if (fr_req && fr_burst && sr_idle && !sr_done) bursts++;
      if (sr_done && fr_we) sr_acc++;
    end
    else if (m.x_req && !xbusy && !x_done) begin
      xbusy <= 1'b1; xl <= 1 + int'(r(1) % 7);
      // XB: a burst's words are the 4 reads of one line, back to back, nothing between (nds_sram reads them on its own)
      if (bk != 0) begin
        if (m.x_we || m.x_addr != {bbase[17:4], 2'(bbase[3:2] + 2'(4 - bk))}) begin
          $display("ERROR at %0d: burst word %0d of %h: %s %h", n, 4 - bk, bbase, m.x_we ? "write" : "read", m.x_addr); errors++;
        end
        bk <= bk - 1;
      end else if (!LOCK && m.x_burst) begin
        if (m.x_we || (!ER && m.x_addr[3:2] != 2'd0)) begin $display("ERROR at %0d: burst starts at %h (we %b)", n, m.x_addr, m.x_we); errors++; end
        bk <= 3; bbase <= m.x_addr; bursts++;
      end
    end
    else if (xbusy) begin
      if (xl > 1) xl <= xl - 1;
      else begin
        xbusy <= 1'b0; x_done <= 1'b1;
        if (m.x_we) begin
          for (int k = 0; k < 4; k++) if (m.x_be[k]) sram[m.x_addr][k*8 +: 8] = m.x_wdata[k*8 +: 8];
        end else x_rdata <= sram[m.x_addr];
      end
    end
    // others' writes: only while the port is off the SRAM (the arbiter's single port)
    inv <= 1'b0;
    if (SR) begin
      // others through the arbiter: a write to the band the CPU never stores to, or a read anywhere (checked)
      if (o_req && o_done) begin
        o_req <= 1'b0;
        if (o_we) begin prev2[o_addr] = prev[o_addr]; wat2[o_addr] = wat[o_addr]; prev[o_addr] = view[o_addr]; wat[o_addr] = n; view[o_addr] = o_wdata; o_writes++; end
        else begin
          if (sr_rdata !== view[o_addr] && !(sr_rdata === prev[o_addr] && n - wat[o_addr] < 16) && !(sr_rdata === prev2[o_addr] && n - wat2[o_addr] < 16)) begin
            errors++; if (errors <= 8) $display("ERROR at %0d: others' read %h gave %h, expected %h", n, o_addr, sr_rdata, view[o_addr]);
          end
          o_reads++;
        end
      end else if (!rst && !o_req && 32'(r(2)[7:0]) < othr) begin
        logic [17:2] w;
        o_req <= 1'b1; o_we <= r(2)[8];
        if (r(2)[8]) begin
          w = {2'b00, 2'b11, r(3)[11:0]};
          if (r(4)[0]) w[11:4] = d_hot[11:4];
        end else w = r(4)[1] ? xa_of(d_hot, wramcnt)[17:2] ^ 16'(r(3)[2:0]) : 16'(r(3));
        o_addr <= w; o_wdata <= r(5);
      end
    end
    else if (!rst && !m.x_req && !xbusy && r(2)[7:0] < 8'd6) begin
      logic [17:2] w; logic [31:0] v;
      w = {2'b00, 2'b11, r(3)[11:0]};
      if (r(4)[0]) w[11:4] = d_hot[11:4];         // often a line the CPU uses
      v = r(5);
      prev2[w] = prev[w]; wat2[w] = wat[w]; prev[w] = view[w]; wat[w] = n; sram[w] = v; view[w] = v;
      inv <= 1'b1; inv_addr <= w;
    end
    // fabric: f_req held until f_ack (a pulse), random latency
    f_ack <= 1'b0;
    if (m.f_req && !fbusy && !f_ack) begin fbusy <= 1'b1; fl <= 1 + int'(r(6) % 11); end
    else if (fbusy) begin
      if (fl > 1) fl <= fl - 1;
      else begin fbusy <= 1'b0; f_ack <= 1'b1; f_rdata <= fab(m.f_addr); end
    end
    // ---- the CPU (arm7_ds): requests only in an ARM7 cycle's first clock (ph 0), answered in its second
    ph <= !ph;
    if (rst) begin i_req <= 1'b0; d_req <= 1'b0; i_out <= 1'b0; d_out <= 1'b0; ph <= 1'b0; end
    else if (!ph) begin
      i_out <= i_req; d_out <= d_req; i_req <= 1'b0; d_req <= 1'b0;
    end else begin
      // fetch: m.i_ok answers the request of the ph 0 clock that just passed
      if (i_out && !m.i_ok && r(7)[9:0] != 0) i_req <= 1'b1;                 // replayed
      else if (r(8)[3:0] == 0) i_req <= 1'b0;                               // an idle cycle
      else begin
        logic [31:0] h; h = r(9);
        if (i_out && m.i_ok) ipc = (h[4:0] == 0) ? place(r(10), 1'b1) : (h[4:0] < 3 ? {ipc[31:6] ^ {16'd0, h[15:6]}, 6'd0} : ipc + 4);
        i_req <= 1'b1; i_addr <= ipc;
      end
      // data
      if (d_out && !m.d_ok && (nodrop || r(11)[9:0] != 0)) d_req <= 1'b1;               // replayed
      else if (r(12)[2:0] != 0) d_req <= 1'b0;
      else begin
        logic [31:0] h, ad; bit sm; h = r(13);
        if (h[3:0] == 0) d_hot = place(r(14), 1'b0);
        ad = h[4] ? d_hot + {h[9:5], 2'b00} : place(r(15), 1'b0);
        if (ad[31:24] == 8'h03 && others_band(xa_of(ad, wramcnt)[17:2]) && h[20]) ad[15:14] = 2'b00;
        sm = smc != 0 && int'(r(19) % 100) < smc && ipc[31:16] == 16'h0380;
        if (sm) ad = ipc ^ {20'd0, r(20)[1:0] == 2'd0 ? 2'd1 : r(20)[1:0], 10'd0};
        d_req <= 1'b1; d_addr <= ad;
        // stores only to SRAM words others never write (the fabric's words stay the hash the checks expect)
        d_we <= (h[21:20] == 2'b11 || sm) && ad[31:24] == 8'h03 && !others_band(xa_of(ad, wramcnt)[17:2]);
        d_be <= h[23:22] == 0 ? 4'hF : h[23:22] == 1 ? (4'b0011 << {h[24], 1'b0}) : (4'b0001 << h[25:24]);
        d_wdata <= r(16);
        if (nodrop) d_addr[1:0] <= h[23:22] == 0 ? 2'd0 : h[23:22] == 1 ? {h[24], 1'b0} : h[25:24];
      end
      // WRAMCNT changes now and then (no request in flight to the window then: none is checked across it)
      if (r(17)[15:0] == 0 && !i_req && !d_req && !i_out && !d_out) wramcnt <= r(18)[1:0];
    end
  end

  // ---- checks: the answer of last clock's request (registered copies of the request)
  logic        i_q = 0, d_q = 0, dw_q = 0;
  logic [31:0] ia_q, da_q;
  logic [3:0]  db_q;
  logic [1:0]  wc_q;
  always_ff @(posedge clk) begin
    i_q <= i_req && !rst; ia_q <= i_addr; d_q <= d_req && !rst; da_q <= d_addr; dw_q <= d_we; db_q <= d_be; wc_q <= wramcnt;
    // OKM (the port's PH0): the answer words only where they answer (i_ok / d_ok); arm7_ds reads them in no other clock
    if (!rst && LOCK && (OKM ? om(a) != om(b) : a != b)) begin
      diffs++;
      if (diffs <= 8) $display("DIFF at %0d: ref %h\n                 new %h", n, a, b);
    end
    // the new port's answers against what the CPU must see
    if (!rst && i_q && b.i_ok) begin
      logic [31:0] e; bit sr;
      sr = ia_q[31:14] == 18'd0 || ia_q[31:24] == 8'h03;
      if (ia_q[31:13] == 19'h4) e = rom(ia_q[12:2]);
      else if (sr) e = view[xa_of(ia_q, wc_q)[17:2]];
      else e = fab(ia_q);
      if (b.i_rdata !== e && !(sr && b.i_rdata === prev[xa_of(ia_q, wc_q)[17:2]] && n - wat[xa_of(ia_q, wc_q)[17:2]] < 16) && !(sr && b.i_rdata === prev2[xa_of(ia_q, wc_q)[17:2]] && n - wat2[xa_of(ia_q, wc_q)[17:2]] < 16)) begin
        errors++; if (errors <= 8) $display("ERROR at %0d: fetch %h gave %h, expected %h", n, ia_q, b.i_rdata, e);
      end
      fetch_chk++;
    end
    if (!rst && d_q && b.d_ok) begin
      if (dw_q) begin
        if (da_q[31:24] == 8'h03) begin
          // (the old word stays allowed for 16 clocks, as after others' writes: a fetch right after the ARM7's own store
          // to code may still see it while the store's check invalidates the line, +smc)
          prev2[xa_of(da_q, wc_q)[17:2]] = prev[xa_of(da_q, wc_q)[17:2]]; wat2[xa_of(da_q, wc_q)[17:2]] = wat[xa_of(da_q, wc_q)[17:2]]; prev[xa_of(da_q, wc_q)[17:2]] = view[xa_of(da_q, wc_q)[17:2]]; wat[xa_of(da_q, wc_q)[17:2]] = n;
          for (int k = 0; k < 4; k++) if (db_q[k]) view[xa_of(da_q, wc_q)[17:2]][k*8 +: 8] = d_wdata_q[k*8 +: 8];
        end
      end else if (da_q[31:24] == 8'h03 || (da_q[31:13] == 19'h4)) begin
        logic [31:0] e;
        e = da_q[31:24] == 8'h03 ? view[xa_of(da_q, wc_q)[17:2]] : rom(da_q[12:2]);
        if (b.d_rdata !== e && !(b.d_rdata === prev[xa_of(da_q, wc_q)[17:2]] && n - wat[xa_of(da_q, wc_q)[17:2]] < 16) && !(b.d_rdata === prev2[xa_of(da_q, wc_q)[17:2]] && n - wat2[xa_of(da_q, wc_q)[17:2]] < 16)) begin
          errors++; if (errors <= 8) $display("ERROR at %0d: load %h gave %h, expected %h", n, da_q, b.d_rdata, e);
        end
        load_chk++;
      end
    end
  end
  logic [31:0] d_wdata_q;
  always_ff @(posedge clk) d_wdata_q <= d_wdata;

  initial begin
    void'($value$plusargs("seed=%d", seed));
    void'($value$plusargs("cycles=%d", cycles));
    void'($value$plusargs("smc=%d", smc));
    nodrop = $test$plusargs("nodrop");
    void'($value$plusargs("othr=%d", othr));
    wait (n == cycles);
    $display("p7lock seed %0d IL %0d DL %0d TPUMP %0d LOCK %0d XB bursts %0d: %0d cycles, %0d fetches and %0d loads checked, %0d errors, %0d lockstep differences",
             seed, IL, DL, TPUMP, LOCK, bursts, cycles, fetch_chk, load_chk, errors, diffs);
    if (SR) $display("p7lock SR HS %0d: %0d ARM7 SRAM stores landed, others %0d writes / %0d reads checked", HS, sr_acc, o_writes, o_reads);
    if (errors == 0 && diffs == 0 && fetch_chk > 1000 && load_chk > 1000) $display("TEST PASSED");
    else $display("TEST FAILED");
    $finish;
  end
endmodule
