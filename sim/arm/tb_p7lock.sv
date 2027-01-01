// nds_arm7_port in lockstep with an earlier revision (nds_arm7_port_ref, sim/arm/tools/p7lock_test.sh), and a data
// scoreboard. One CPU-like request stream (fetch and data requests replayed until answered, sometimes dropped, random
// idle clocks; addresses with locality over ARM7 WRAM, shared WRAM, BIOS7, the boot ROM and the fabric), an SRAM with
// random latency, a fabric with random latency, and writes by others into SRAM words the port caches (inv).
//   LOCK = 1: both ports get the same inputs (answered to the reference's requests); every output must be the same
//             every clock (the default IW = DW = 1 against the revision before).
//   always:   every answered fetch and load of the new port must return the word the CPU should see (its own stores
//             at their acceptance, others' writes). When the old word is still right is old_ok's rule: with the shared cache
//             (UC) only for a request no later than the clock the other's write was done, and never after an own store. (Until
//             2026-12-23 it was allowed for 16 clocks after any write, and the old word in the first load after an ARM7 DMA,
//             3 clocks after the last write, passed.) Others write only a band the CPU does not store to, so no ordering between the two is needed.
//   SR = 1 (LOCK 0): the port's SRAM side is the real nds_fr_arb (HS) and nds_sram, on a chip model that drives a half
//             only after its address has been stable for 3 clocks (tb_sram's); others' writes and checked reads go
//             through the arbiter's fabric side (inv from the arbiter; a fabric read must see the ARM7's stores)
`timescale 1ns/1ps
module tb_p7lock;
  parameter int IL = 5, DL = 4, TPUMP = 0, LOCK = 1, IW = 1, XB = 0, ER = 0, SR = 0, HS = 0, ERD = 0, DW = 1, DPK = 0, ITD = 0, PH0 = 0, SB = 0, AFREE = 0, HNQ = 0, TDROP = 0, LDH = 0, SF_M10K = 0, IVH = 0;
  localparam int SFA = 2, FP = 1, STREAM = 0, EA = 0, OCW = 0, IRQR = 0, FT = 0, UC = 0, SPIR = 0, MIR = 0;   // (parameters of claude/arm7-zelda's port, whose bench this is)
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
  bit          ow [0:65535], ow2 [0:65535];   // that write (wat, wat2) was another master's
  int          omax = 150;
  initial void'($value$plusargs("omax=%d", omax));
  int          itol = 16;           // two caches (UC 0): a fetch may give the old word this long (+itol)
  // the old word v at clock n for a request of clock n - 1 (f: a fetch). Others' write was done at wat: the ARM7 can know of it 3
  // clocks later at the earliest (its own DMA's last write: nds_fr_arb's done, the fabric's done, the DMA's end, run)
  function automatic bit old_ok(input logic [17:2] w, input logic [31:0] v, input bit f);
    int t, t2;
    if (UC != 0) begin t = ow[w] ? 2 : 0; t2 = ow2[w] ? 2 : 0; end
    else begin t = f ? itol : ow[w] ? 4 : 0; t2 = f ? itol : ow2[w] ? 4 : 0; end
    return (v === prev[w] && n - wat[w] < t) || (v === prev2[w] && n - wat2[w] < t2);
  endfunction
  // +mir=1 (MIR): others write main RAM's lines, often the fetch's, through one of its four mirrors (a line's words change with
  // msalt; not while the port reads one)
  int          mir = 0;
  logic [31:0] msalt [0:4095], msaltp [0:4095];
  longint      mwat [0:4095], mir_n = 0;
  logic        wr_mon = 0; logic [31:0] wr_addr = 0;
  initial for (int i = 0; i < 4096; i++) begin msalt[i] = 0; msaltp[i] = 0; mwat[i] = -100; end
  initial for (int i = 0; i < 65536; i++) begin sram[i] = mix(32'(i) * 32'h01000193); view[i] = sram[i]; prev[i] = sram[i]; wat[i] = -100; prev2[i] = sram[i]; wat2[i] = -100; ow[i] = 0; ow2[i] = 0; end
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
  function automatic logic [31:0] fabm(input logic [31:0] a); return a[27:24] == 4'h2 ? fab({a[31:24], 2'b00, a[21:0]}) ^ msalt[a[15:4]] : fab(a); endfunction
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
  logic [1:0]  d_left = 0;           // FT: a block load's words after this one
  int          ldm_n = 0; longint ldm_w = 0, fl_chk = 0;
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
  logic fr_pre;
  logic        fr_req, fr_we, fr_burst;
  logic [17:2] fr_addr;
  logic [3:0]  fr_be;
  logic [31:0] fr_wdata;
  logic [16:0] sram_a; wire [15:0] sram_dq; logic oe_n, we_n, ub_n, lb_n;
  longint      sr_acc = 0, o_reads = 0, o_writes = 0;
  // FP: a read by others may give any value its word had between its request and its answer (the ARM7's stores after
  // the request may pass it or not), never an older one: o_seen holds them. And how long others wait, the longest
  logic [31:0] o_seen [$];
  longint      o_t0 = 0, o_wmax = 0, o_wsum = 0, o_n = 0;
  // IRQR: IME, IE, IF (0x04000208, 210, 214) as plain registers at the fabric's end (rg), and as the ARM7 must see them (rv)
  // SPIR: SPICNT / SPIDATA (0x040001C0) as a fourth one
  logic [31:0] rg [4] = '{default: 0}, rv [4] = '{default: 0};
  longint      q_lds = 0, q_wait = 0;
  function automatic int qi(input logic [31:0] a); return IRQR == 0 ? -1 : a[31:2] == 30'(32'h04000208 >> 2) ? 0 : a[31:2] == 30'(32'h04000210 >> 2) ? 1 : a[31:2] == 30'(32'h04000214 >> 2) ? 2 : SPIR != 0 && a[31:2] == 30'(32'h040001C0 >> 2) ? 3 : -1; endfunction
  // OCW: nds_wram7 between the arbiter and the SRAM
  logic [17:2] w_ia, w_da; logic w_d, w_we; logic [3:0] w_be; logic [31:0] w_iq, w_dd, w_dq;
  logic        pp_req, pp_done, pp_last; logic [31:0] pp_rdata;
    assign pp_req = fr_req; assign w_iq = '0; assign w_dq = '0;
    if (SR) begin : g_p assign sr_done = pp_done; assign sr_last = pp_last; assign sr_rdata = pp_rdata; end
  generate if (SR) begin : g_sr
    nds_fr_arb #(.HS(HS != 0), .SNP(SB != 0)) u_arb (.clk, .rst, .l_req(1'b0), .l_addr(16'd0), .l_wdata(32'd0), .l_done(),
      .a_req(b.x_req), .a_we(b.x_we), .a_addr(b.x_addr), .a_be(b.x_be), .a_wdata(b.x_wdata), .a_stores(b.x_stores), .a_burst(b.x_burst),
      .a_done, .f_req(o_req), .f_we(o_we), .f_addr(o_addr), .f_be(4'hF), .f_wdata(o_wdata), .f_done(o_done),
      .inv(sr_inv), .inv_addr(sr_inv_a), .fr_req, .fr_pre, .fr_we, .fr_addr, .fr_be, .fr_wdata, .fr_done(sr_done), .fr_last(sr_last), .fr_burst);
    nds_sram #(.AFREE(AFREE != 0), .HNQ(HNQ != 0)) u_sram (.clk, .rst, .req(pp_req), .pre(fr_pre), .burst(fr_burst), .we(fr_we), .addr(fr_addr), .be(fr_be), .wdata(fr_wdata),
      .done(pp_done), .last(pp_last), .rdata(pp_rdata), .sram_a, .sram_dq, .sram_oe_n(oe_n), .sram_we_n(we_n), .sram_ub_n(ub_n), .sram_lb_n(lb_n));
    assign sr_idle = u_sram.st == 0;
  end else begin : g_nosr
    assign sr_idle = 1'b0;
    assign a_done = 1'b0; assign o_done = 1'b0; assign sr_done = 1'b0; assign sr_last = 1'b0; assign sr_inv = 1'b0;
    assign sr_rdata = '0; assign sr_inv_a = '0; assign sram_a = '0; assign oe_n = 1'b1; assign we_n = 1'b1; assign ub_n = 1'b1; assign lb_n = 1'b1;
  end endgenerate
  // the chip (halves; the scoreboard's sram[] is not used under SR)
  logic [15:0] chip [0:131071];
  initial for (int i = 0; i < 65536; i++) begin chip[2*i] = sram[i][15:0]; chip[2*i+1] = sram[i][31:16]; end
  logic x_ea; logic [17:2] x_ea_a;
  // the pins: a half reads right only in the 4th clock after its address (55 ns) and the 3rd after OE# (30 ns), and OE# is
  // high 2 clocks before the FPGA drives the bus
  int oel = 0, oeh = 9; logic drv, drv_q = 0;
  generate if (SR) begin : g_drv assign drv = g_sr.u_sram.dq_oe; end else begin : g_nodrv assign drv = 1'b0; end endgenerate
  always @(posedge clk) begin
    oel <= oe_n ? 0 : oel + 1; oeh <= oe_n ? oeh + 1 : 0; drv_q <= drv;
    if (SR && !rst && ((drv && !drv_q && oeh < 2) || (drv && !oe_n))) begin errors++; if (errors <= 8) $display("ERROR at %0d: bus driven %0d clocks after OE#", n, oeh); end
  end
  logic [16:0] pa = '1; int stable = 0;
  always @(posedge clk) begin stable <= (sram_a == pa) ? stable + 1 : 1; pa <= sram_a; end
  assign sram_dq = (SR && !oe_n && we_n) ? (stable >= 3 && oel >= 2 && sram_a == pa ? chip[sram_a] : 16'hDEAD) : 16'bz;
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
  // +spur=N (SR): checks nobody's write asked for, N / 256 of the clocks 5 or more after the last one (8 N / 256 while a fill's last word is on its way): they may only cost a fill, and
  // meet moments that others' writes, each a whole SRAM access apart, do not. The line fetched or loaded, or the last store's word
  // (two caches, UC 0: none while others' write runs. A check one clock after another is lost there if a store holds the slot, ck_h;
  // real ones are inv_min clocks apart at the least, printed at the end)
  int          spur = 0, sp_c = 0;
  longint      inv_l = -1000, inv_min = 1000;
  logic        sp_v = 0; logic [17:2] sp_a = 0;
  always_ff @(posedge clk) begin
    logic [31:0] t;
    sp_v <= 1'b0; sp_c <= sr_inv || sp_v ? 0 : sp_c + 1;
    t = r(31)[0] ? i_addr : d_addr;
    if (sr_inv) begin if (n - inv_l < inv_min) inv_min = n - inv_l; inv_l = n; end
    if (!rst && sp_c >= 4 && !sr_inv && (UC != 0 || !(o_req && o_we)) && 32'(r(30)[7:0]) < (u_new.fl_v && u_new.fl_k == 2'd3 ? 8 * spur : spur) && t[31:24] == 8'h03) begin
      sp_v <= 1'b1; sp_c <= 0; sp_a <= {xa_of(t, wramcnt)[17:4], r(31)[1] ? xa_of(t, wramcnt)[3:2] : r(31)[3:2]};
    end
  end
  wire         p_inv = SR ? sr_inv || sp_v : inv;
  logic [17:2] iv_h = 0;                          // (it stands until the next, as nds_fr_arb's does: IVH)
  always_ff @(posedge clk) if (p_inv) iv_h <= p_inv_a;
  wire  [17:2] p_inv_a = SR ? (sr_inv ? sr_inv_a : sp_v ? sp_a : iv_h) : inv_addr;
  nds_arm7_port #(.IL(IL), .DL(DL), .TPUMP(TPUMP), .IW(IW), .XB(XB), .ER(ER), .XH(HS != 0), .ERD(ERD != 0), .DW(DW), .DPK(DPK != 0), .ITD(ITD != 0), .PH0(PH0 != 0), .TDROP(TDROP != 0), .LDH(LDH != 0), .IVH(IVH != 0), .SF_M10K(SF_M10K), .SB(SB)) u_new (.clk, .clk2, .rst, .wramcnt,
    .i_req, .i_addr(ia_new), .i_rdata(b.i_rdata), .i_ok(b.i_ok), .d_req, .d_we, .d_be, .d_addr, .d_wdata, .d_rdata(b.d_rdata), .d_ok(b.d_ok),
    .ib_addr(b.ib_addr), .i_boot_q, .db_addr(b.db_addr), .d_boot(b.d_boot), .d_boot_q,
    .x_req(b.x_req), .x_we(b.x_we), .x_addr(b.x_addr), .x_be(b.x_be), .x_wdata(b.x_wdata), .x_stores(b.x_stores), .x_burst(b.x_burst), .x_done(p_done), .x_rdata(p_rdata),
    .o_req(SR ? o_req : 1'b0), .o_done(o_done), .o_addr(o_addr[17:4]),
    .inv(p_inv), .inv_addr(p_inv_a), .f_req(b.f_req), .f_we(b.f_we), .f_addr(b.f_addr), .f_be(b.f_be), .f_wdata(b.f_wdata), .f_ack, .f_rdata,
    .wr_mon, .wr_addr);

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
  // way of a 4-way 4 KB fetch cache), code written while that set may be filling (IW 4's set check); a quarter of them into the
  // fetch's own line
  // +nodrop: a refused load is asked again until it is answered, as arm7_ds does (else one in 1,024 is dropped), and a byte's or
  // halfword's address has its low bits
  bit          nodrop = 0;
  int          smc = 0;
  int          stm = 0, run_n = 0;  // +stm=N: N % of data accesses start a run of 2-33 stores to rising words
  int          othr = 12;           // SR: others' accesses start when r(2)[7:0] < othr (+othr=N; 256: every free clock)
  logic        i_out = 0, d_out = 0;             // a request went out in the last ph 0 clock
  logic        ph = 0;
  logic [31:0] d_hot = 32'h0380_1000;
  // others write only WRAM 0x0380_C000-0x0380_FFFF (the CPU never stores there)
  // +hot=1: every ARM7 WRAM address goes to 8 tags of 4 sets (bits 14:12, 11, 4), and others write word 3 of every line there, the
  // CPU words 0-2: lines are evicted, cleared, stored into and filled at the same time
  // +race=1 (with hot): a quarter of others' writes go to the CPU's words. Which write came last is not checked then: once both have
  // left the word alone for RT clocks, the CPU must read what the SRAM chip holds
  // +aft=N: after N % of others' writes the ARM7's next load or fetch is of the word just written, asked 1 to 6 clocks after the
  // write was done (it asks for no new data while such a write runs: its own DMA, whose last write and first load after it are 3 apart)
  int          aft = 0, aft_d = 0;
  logic        aft_s = 0, aft_v = 0, aft_i = 0;
  logic [31:0] aft_a = 0;
  longint      aft_t = 0, aft_c [0:7], aft_f [0:7];
  initial for (int i = 0; i < 8; i++) begin aft_c[i] = 0; aft_f[i] = 0; end
  int          hot = 0, race = 0;
  localparam int RT = 1000;
  longint      cst [0:65535], ost [0:65535];
  bit          tn [0:65535];
  longint      tn_n = 0, tn_chk = 0;
  initial for (int i = 0; i < 65536; i++) begin cst[i] = -100000; ost[i] = -100000; tn[i] = 1'b0; end
  function automatic logic [31:0] hm(input logic [31:0] a); return hot != 0 && a[31:16] == 16'h0380 ? {a[31:16], 1'b0, a[14:11], 6'd0, a[4:0]} : a; endfunction
  function automatic bit raced(input logic [17:2] w);
    if (!tn[w]) return 1'b0;
    if (n - cst[w] < RT || n - ost[w] < RT || (o_req && o_we && o_addr == w)) return 1'b1;   // (a write under way: half of it may be in)
    tn[w] = 1'b0; tn_chk++;
    view[w] = {chip[{w, 1'b1}], chip[{w, 1'b0}]}; prev[w] = view[w]; prev2[w] = view[w];
    return 1'b0;
  endfunction
  function automatic bit others_band(input logic [17:2] w); return w[17:16] == 2'b00 && (hot != 0 ? w[3:2] == 2'd3 : w[15:14] == 2'b11); endfunction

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
      if (o_req && view[o_addr] !== o_seen[$]) o_seen.push_back(view[o_addr]);
      if (o_req && o_done) begin
        o_req <= 1'b0;
        if (o_we && aft_s && o_addr[17:16] == 2'b00) begin aft_v = 1'b1; aft_a = {16'h0380, o_addr[15:2], 2'b00}; aft_i = r(35)[0]; aft_d = int'(r(35)[2:1]); aft_t = n; end
        aft_s = 1'b0;
        o_n++; o_wsum += n - o_t0; if (n - o_t0 > o_wmax) o_wmax = n - o_t0;
        if (o_we) begin ost[o_addr] = n; if (race != 0 && n - cst[o_addr] < RT) begin tn[o_addr] = 1'b1; tn_n++; end prev2[o_addr] = prev[o_addr]; wat2[o_addr] = wat[o_addr]; ow2[o_addr] = ow[o_addr]; ow[o_addr] = 1'b1; prev[o_addr] = view[o_addr]; wat[o_addr] = n; view[o_addr] = o_wdata; o_writes++; end
        else begin
          bit seen; seen = 1'b0;
          if (FP != 0 || OCW != 0) foreach (o_seen[q]) if (o_seen[q] === sr_rdata) seen = 1'b1;
          if (!raced(o_addr) && !seen && sr_rdata !== view[o_addr] && !(sr_rdata === prev[o_addr] && n - wat[o_addr] < 16) && !(sr_rdata === prev2[o_addr] && n - wat2[o_addr] < 16)) begin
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
        if (hot != 0 && w[17:16] == 2'b00) begin
          logic [31:0] t;                                                   // half: the data's line, a quarter: the fetch's, else any
          t = r(4)[3] ? d_hot : r(4)[4] ? ipc : {16'h0380, r(3)[15:0]};
          t = hm({16'h0380, t[15:0]});
          w = {2'b00, t[15:4], r(2)[8] && !(race != 0 && r(4)[6:5] == 2'd0) ? 2'd3 : r(3)[17:16]};
        end
        aft_s = r(2)[8] && int'(r(36) % 100) < aft;
        o_addr <= w; o_wdata <= r(5); o_t0 = n; o_seen = {}; o_seen.push_back(view[w]);
      end
    end
    else if (!rst && !m.x_req && !xbusy && r(2)[7:0] < 8'd6) begin
      logic [17:2] w; logic [31:0] v;
      w = {2'b00, 2'b11, r(3)[11:0]};
      if (r(4)[0]) w[11:4] = d_hot[11:4];         // often a line the CPU uses
      v = r(5);
      prev2[w] = prev[w]; wat2[w] = wat[w]; ow2[w] = ow[w]; ow[w] = 1'b1; prev[w] = view[w]; wat[w] = n; sram[w] = v; view[w] = v;
      inv <= 1'b1; inv_addr <= w;
    end
    // others' writes to main RAM (+mir), between two of the port's accesses
    wr_mon <= 1'b0;
    if (mir != 0 && !rst && !m.f_req && !fbusy && !f_ack && !u_new.rp_v && !u_new.rb_v && !u_new.wb_v && r(32)[2:0] == 0) begin
      logic [11:0] l;
      l = ipc[31:24] == 8'h02 && r(32)[4:3] != 0 ? ipc[15:4] : r(33)[11:0];
      if (32'(n - mwat[l]) > 8) begin
        wr_mon <= 1'b1; wr_addr <= {8'h02, r(32)[6:5], 6'd0, l, r(32)[8:7], 2'b00};
        if (r(32)[6:5] != 0 && ((u_new.il_v[0] && u_new.il_a[0][15:4] == l && u_new.il_a[0][27:24] == 4'h2) || (u_new.il_v[1] && u_new.il_a[1][15:4] == l && u_new.il_a[1][27:24] == 4'h2))) mir_n++;
        msaltp[l] = msalt[l]; msalt[l] = r(34); mwat[l] = n;
      end
    end
    // fabric: f_req held until f_ack (a pulse), random latency
    f_ack <= 1'b0;
    if (m.f_req && !fbusy && !f_ack) begin fbusy <= 1'b1; fl <= 1 + int'(r(6) % 11); end
    else if (fbusy) begin
      if (fl > 1) fl <= fl - 1;
      else begin fbusy <= 1'b0; f_ack <= 1'b1; f_rdata <= qi(m.f_addr) >= 0 ? rg[qi(m.f_addr)] : fabm(m.f_addr);
        if (m.f_we && qi(m.f_addr) >= 0) for (int k = 0; k < 4; k++) if (m.f_be[k]) rg[qi(m.f_addr)][k*8 +: 8] <= m.f_wdata[k*8 +: 8]; end
    end
    // ---- the CPU (arm7_ds): requests only in an ARM7 cycle's first clock (ph 0), answered in its second
    ph <= !ph;
    if (rst) begin i_req <= 1'b0; d_req <= 1'b0; i_out <= 1'b0; d_out <= 1'b0; ph <= 1'b0; end
    else if (!ph) begin
      i_out <= i_req; d_out <= d_req; i_req <= 1'b0; d_req <= 1'b0;
    end else begin
      // fetch: m.i_ok answers the request of the ph 0 clock that just passed
      if (i_out && !m.i_ok && r(7)[9:0] != 0) i_req <= 1'b1;                 // replayed
      else if (aft_v && aft_i && n >= aft_t + aft_d) begin
        ipc = aft_a; i_req <= 1'b1; i_addr <= aft_a; aft_v = 1'b0; aft_f[3'(n + 1 - aft_t)]++;
      end
      else if (r(8)[3:0] == 0) i_req <= 1'b0;                               // an idle cycle
      else begin
        logic [31:0] h; h = r(9);
        if (i_out && m.i_ok) ipc = (h[4:0] == 0) ? place(r(10), 1'b1) : (h[4:0] < 3 ? {ipc[31:6] ^ {16'd0, h[15:6]}, 6'd0} : mir != 0 && ipc[31:24] == 8'h02 ? {ipc[31:16], 16'(ipc[15:0] + 16'd4)}      // (this model of main RAM repeats every 64 KiB, the port's does not)
                                        : ipc + 4);
        i_req <= 1'b1; i_addr <= hm(ipc);
      end
      // data
      if (aft_v && n - aft_t > 5) aft_v = 1'b0;                              // (the slot was not free in time)
      if (d_out && !m.d_ok && (nodrop || r(11)[9:0] != 0)) d_req <= 1'b1;               // replayed
      else if (ldm_n != 0) begin                                            // FT: a block load's next word
        ldm_n = ldm_n - 1; ldm_w++;
        d_req <= 1'b1; d_addr <= d_addr + 4; d_left <= ldm_n > 3 ? 2'd3 : 2'(ldm_n);
      end
      else if (run_n != 0) begin
        logic [31:0] ad;
        run_n = run_n - 1;
        ad = hm({d_addr[31:14], 12'(d_addr[13:2] + 1), 2'b00});
        d_req <= 1'b1; d_we <= hot == 0 || !others_band(ad[17:2]); d_be <= 4'hF; d_wdata <= r(16); d_addr <= ad;
      end
      else if (aft_v && !aft_i && n >= aft_t + aft_d) begin
        d_req <= 1'b1; d_we <= 1'b0; d_be <= 4'hF; d_addr <= aft_a; d_left <= 2'd0; aft_v = 1'b0; aft_c[3'(n + 1 - aft_t)]++;
      end
      else if (aft_s || aft_v || r(12)[2:0] != 0) d_req <= 1'b0;
      else if (stm != 0 && int'(r(21) % 100) < stm) begin
        logic [31:0] ad;
        run_n = 1 + int'(r(22) % 33);
        ad = hm({16'h0380, 2'b00, r(23)[1:0] == 0 ? 12'(r(24)) : 12'(d_hot[13:2] ^ r(24)[3:0]), 2'b00});
        d_req <= 1'b1; d_we <= hot == 0 || !others_band(ad[15:2]); d_be <= 4'hF; d_wdata <= r(16);
        d_addr <= ad;
      end
      else begin
        logic [31:0] h, ad; bit sm; h = r(13);
        if (h[3:0] == 0) d_hot = place(r(14), 1'b0);
        ad = h[4] ? d_hot + {h[9:5], 2'b00} : place(r(15), 1'b0);
        if (ad[31:24] == 8'h03 && others_band(xa_of(ad, wramcnt)[17:2]) && h[20]) ad[15:14] = 2'b00;
        sm = smc != 0 && int'(r(19) % 100) < smc && ipc[31:16] == 16'h0380;
        if (sm) ad = ipc ^ {20'd0, r(20)[1:0] == 2'd0 ? 2'd1 : r(20)[1:0], 10'd0};
        if (sm && r(20)[3:2] == 2'd0) ad = {ipc[31:4], r(20)[5:4], 2'b00};     // a quarter: the very line being fetched (its fill may run)
        ad = hm(ad);
        d_req <= 1'b1; d_addr <= ad;
        // stores only to SRAM words others never write (the fabric's words stay the hash the checks expect)
        d_we <= (h[21:20] == 2'b11 || sm) && ad[31:24] == 8'h03 && !others_band(xa_of(ad, wramcnt)[17:2]);
        d_be <= h[23:22] == 0 ? 4'hF : h[23:22] == 1 ? (4'b0011 << {h[24], 1'b0}) : (4'b0001 << h[25:24]);
        d_wdata <= r(16);
        if (nodrop) d_addr[1:0] <= h[23:22] == 0 ? 2'd0 : h[23:22] == 1 ? {h[24], 1'b0} : h[25:24];
        d_left <= 2'd0;
        if (FT != 0 && r(27)[1:0] != 0 && !sm) begin                        // loads of the fabric's words: most of them blocks of 1-16
          d_we <= 1'b0; d_be <= 4'hF; d_addr <= {16'h0200, 2'b00, r(28)[11:0], 2'b00};
          ldm_n = int'(r(29)[3:0]); d_left <= ldm_n > 3 ? 2'd3 : 2'(ldm_n);
        end else if (IRQR != 0 && r(25)[2:0] == 0) begin
          d_addr <= r(26)[1:0] == 0 ? 32'h04000208 : r(26)[1:0] == 1 ? 32'h04000210 : SPIR != 0 && r(26)[3] ? 32'h040001C0 : 32'h04000214; d_we <= r(26)[2]; d_be <= 4'hF;
        end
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
    // OCW: ARM7 WRAM, shared WRAM and BIOS7 are never refused
    if (OCW != 0 && !rst && ((i_q && !b.i_ok && (ia_q[31:14] == 0 || ia_q[31:24] == 8'h03)) || (d_q && !b.d_ok && (da_q[31:14] == 0 || da_q[31:24] == 8'h03)))) begin
      errors++; if (errors <= 8) $display("ERROR at %0d: a WRAM access refused", n);
    end
    // the new port's answers against what the CPU must see
    if (!rst && i_q && b.i_ok) begin
      logic [31:0] e; bit sr;
      sr = ia_q[31:14] == 18'd0 || ia_q[31:24] == 8'h03;
      if (ia_q[31:13] == 19'h4) e = rom(ia_q[12:2]);
      else if (sr) begin void'(raced(xa_of(ia_q, wc_q)[17:2])); e = view[xa_of(ia_q, wc_q)[17:2]]; end
      else e = fabm(ia_q);
      if (!(sr && raced(xa_of(ia_q, wc_q)[17:2])) && b.i_rdata !== e && !(sr && old_ok(xa_of(ia_q, wc_q)[17:2], b.i_rdata, 1'b1)) && !(ia_q[31:24] == 8'h02 && n - mwat[ia_q[15:4]] < 3 && b.i_rdata === (fabm(ia_q) ^ msalt[ia_q[15:4]] ^ msaltp[ia_q[15:4]]))) begin
        errors++; if (errors <= 8) $display("ERROR at %0d: fetch %h gave %h, expected %h", n, ia_q, b.i_rdata, e);
      end
      fetch_chk++;
    end
    if (!rst && d_q && !dw_q && qi(da_q) >= 0) begin
      if (!b.d_ok) q_wait++;
      else begin
        q_lds++;
        if (b.d_rdata !== rv[qi(da_q)]) begin errors++; if (errors <= 8) $display("ERROR at %0d: register load %h gave %h, expected %h", n, da_q, b.d_rdata, rv[qi(da_q)]); end
      end
    end
    if (!rst && d_q && dw_q && b.d_ok && qi(da_q) >= 0) rv[qi(da_q)] = d_wdata_q;
    if (!rst && d_q && b.d_ok) begin
      if (dw_q) begin
        if (da_q[31:24] == 8'h03) begin
          // (UC 0: a fetch right after the ARM7's own store to code may still see the old word while the store's check
          // invalidates the line, +smc: old_ok's itol)
          if (race != 0 && ((o_req && o_we && o_addr == xa_of(da_q, wc_q)[17:2]) || n - ost[xa_of(da_q, wc_q)[17:2]] < RT)) begin tn[xa_of(da_q, wc_q)[17:2]] = 1'b1; tn_n++; end
          cst[xa_of(da_q, wc_q)[17:2]] = n;
          prev2[xa_of(da_q, wc_q)[17:2]] = prev[xa_of(da_q, wc_q)[17:2]]; wat2[xa_of(da_q, wc_q)[17:2]] = wat[xa_of(da_q, wc_q)[17:2]]; ow2[xa_of(da_q, wc_q)[17:2]] = ow[xa_of(da_q, wc_q)[17:2]]; ow[xa_of(da_q, wc_q)[17:2]] = 1'b0; prev[xa_of(da_q, wc_q)[17:2]] = view[xa_of(da_q, wc_q)[17:2]]; wat[xa_of(da_q, wc_q)[17:2]] = n;
          for (int k = 0; k < 4; k++) if (db_q[k]) view[xa_of(da_q, wc_q)[17:2]][k*8 +: 8] = d_wdata_q[k*8 +: 8];
        end
      end else if (da_q[31:24] == 8'h03 || (da_q[31:13] == 19'h4)) begin
        logic [31:0] e; bit rc;
        rc = da_q[31:24] == 8'h03 && raced(xa_of(da_q, wc_q)[17:2]);
        e = da_q[31:24] == 8'h03 ? view[xa_of(da_q, wc_q)[17:2]] : rom(da_q[12:2]);
        if (!rc && b.d_rdata !== e && !old_ok(xa_of(da_q, wc_q)[17:2], b.d_rdata, 1'b0)) begin
          errors++; if (errors <= 8) $display("ERROR at %0d: load %h gave %h, expected %h", n, da_q, b.d_rdata, e);
        end
        load_chk++;
      end else if (qi(da_q) < 0) begin                                      // the fabric's words
        if (b.d_rdata !== fabm(da_q) && !(da_q[31:24] == 8'h02 && n - mwat[da_q[15:4]] < 3 && b.d_rdata === (fabm(da_q) ^ msalt[da_q[15:4]] ^ msaltp[da_q[15:4]]))) begin errors++; if (errors <= 8) $display("ERROR at %0d: fabric load %h gave %h, expected %h", n, da_q, b.d_rdata, fab(da_q)); end
        fl_chk++;
      end
    end
  end
  // +tw=WORD (hex, bits 17:2 of the SRAM address): everything that happens to that word, from clock +tf on
  logic [17:2] tw = '0; bit tw_on = 0; longint tf = 0;
  initial begin tw_on = $value$plusargs("tw=%h", tw); void'($value$plusargs("tf=%d", tf)); end
  always @(posedge clk) if (tw_on && !rst && n >= tf) begin
    if (o_req && o_done && o_we && o_addr == tw) $display("tw %0d: others' write %h done (view %h)", n, o_wdata, view[tw]);
    if (p_inv) $display("tw %0d: check asked (%s) for %h%s; store lookup %b", n, sr_inv ? "write" : "stray", p_inv_a, p_inv_a == tw ? " = the word" : "", u_new.su_v);
    if (d_q && dw_q && b.d_ok && da_q[31:24] == 8'h03 && xa_of(da_q, wc_q)[17:2] == tw) $display("tw %0d: ARM7 store %h be %b accepted", n, d_wdata, db_q);
    if (d_q && !dw_q && b.d_ok && da_q[31:24] == 8'h03 && xa_of(da_q, wc_q)[17:2] == tw) $display("tw %0d: load gives %h", n, b.d_rdata);
    if (i_q && b.i_ok && ia_q[31:24] == 8'h03 && xa_of(ia_q, wc_q)[17:2] == tw) $display("tw %0d: fetch gives %h", n, b.i_rdata);
    if (!we_q && we_n && sram_a[16:1] == tw) $display("tw %0d: chip half %0d written %h", n, sram_a[0], sram_dq);
  end
  logic [31:0] d_wdata_q;
  longint      rf_i = 0, rf_d = 0;                   // requests refused (each asked again 2 clocks later)
  always_ff @(posedge clk) if (!rst) begin rf_i += (i_q && !b.i_ok) ? 2 : 0; rf_d += (d_q && !b.d_ok) ? 2 : 0; end
  always_ff @(posedge clk) d_wdata_q <= d_wdata;

  initial begin
    void'($value$plusargs("seed=%d", seed));
    void'($value$plusargs("cycles=%d", cycles));
    void'($value$plusargs("smc=%d", smc));
    nodrop = $test$plusargs("nodrop");
    void'($value$plusargs("othr=%d", othr));
    void'($value$plusargs("stm=%d", stm));
    void'($value$plusargs("hot=%d", hot));
    void'($value$plusargs("spur=%d", spur));
    void'($value$plusargs("race=%d", race));
    void'($value$plusargs("aft=%d", aft));
    void'($value$plusargs("mir=%d", mir));
    void'($value$plusargs("itol=%d", itol));
    wait (n == cycles);
    $display("p7lock seed %0d IL %0d DL %0d TPUMP %0d LOCK %0d XB bursts %0d: %0d cycles, %0d fetches and %0d loads checked, %0d errors, %0d lockstep differences",
             seed, IL, DL, TPUMP, LOCK, bursts, cycles, fetch_chk, load_chk, errors, diffs);
    if (SR) $display("p7lock SR others' wait: mean %0.1f, longest %0d clocks", real'(o_wsum) / real'(o_n + 1), o_wmax);
    if (SR) $display("p7lock SR refused: fetch %0d, data %0d clocks; SFA %0d FP %0d STREAM %0d", rf_i, rf_d, SFA, FP, STREAM);
    $display("p7lock fabric loads checked %0d, block words %0d", fl_chk, ldm_w);
    if (SR) $display("p7lock closest two checks of others' writes: %0d clocks", inv_min);
    if (race != 0) $display("p7lock race: %0d writes to a word the other side had just written, %0d such words checked against the chip", tn_n, tn_chk);
    if (aft != 0) $display("p7lock aft: loads of the word 1..6 clocks after others' write: %0d %0d %0d %0d %0d %0d; fetches %0d %0d %0d %0d %0d %0d", aft_c[1], aft_c[2], aft_c[3], aft_c[4], aft_c[5], aft_c[6], aft_f[1], aft_f[2], aft_f[3], aft_f[4], aft_f[5], aft_f[6]);
    if (mir != 0) $display("p7lock mir: %0d writes through a mirror to a line in a fetch buffer", mir_n);
    if (IRQR != 0) $display("p7lock IRQR: %0d register loads, %0d of their requests refused", q_lds, q_wait);
    if (SR) $display("p7lock SR HS %0d: %0d ARM7 SRAM stores landed, others %0d writes / %0d reads checked", HS, sr_acc, o_writes, o_reads);
    // SB: others wait for the word being written, a fill, their line's four words and a turn, never for a run of stores
    if (SB != 0 && o_wmax > omax) begin errors++; $display("ERROR: others waited %0d clocks (at most %0d)", o_wmax, omax); end
    if (errors == 0 && diffs == 0 && fetch_chk > 1000 && load_chk > 1000 && fl_chk > 1000 && (FT == 0 || ldm_w > 1000) && (aft == 0 || (aft_c[3] > 100 && aft_f[3] > 100)) && (mir == 0 || mir_n > 100)) $display("TEST PASSED");
    else $display("TEST FAILED");
    $finish;
  end
endmodule
