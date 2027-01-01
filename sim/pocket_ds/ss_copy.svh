// The save states' SRAM copies of the registers against the writes nds_io itself took (docs/results/dma-ds-rate-20261222, "The
// save path"). Always on with +ss_save / +ss_load. The model of each copy: io_req's writes after the release, by CPU and
// word, with their byte enables (not nds_fabric's own idea of them, so SS_Q's queue is checked, not trusted).
// - The program starts: 40 us later (every copy written; the program reads them far later) each copy written since the
//   release must be the last write. +sscopy_stop ends the run there (a planted bug's).
// - A save's copies go to +sscopy_out=F; a load ends: the copies must be those of +sscopy_in=F (the round trip).
logic [31:0] scm [4096], scm_in [4096]; logic [3:0] scv [4096]; integer sc_n = 0, sc_bad = 0; reg [8*256-1:0] sc_f;
initial foreach (scv[i]) begin scv[i] = 0; scm[i] = 0; end
function automatic [31:0] sc_sram(input integer w); sc_sram = {u_sram.mem[32'h10000 + 2 * w + 1], u_sram.mem[32'h10000 + 2 * w]}; endfunction
always @(posedge dut.clk_sys) if (imp_frame >= 0 && !dut.ds.ss_mode && dut.ds.io_req && dut.ds.io_we && !dut.ds.io_addr[12] && dut.ds.io_addr[12:2] != 11'h3C7     // (not nds_ss's own register: the write that turns the save mode on is never kept)
        && (dut.ds.io_addr[11:10] == 2'd0 || dut.ds.io_addr[11:10] == 2'd3 || dut.ds.io_cpu && dut.ds.io_addr[11:9] == 3'd2)) begin
    automatic integer w = {20'd0, dut.ds.io_cpu, dut.ds.io_addr[12:2]};
    sc_n++; scv[w] |= dut.ds.io_be;
    for (int b = 0; b < 4; b++) if (dut.ds.io_be[b]) scm[w][b*8 +: 8] = dut.ds.io_wdata[b*8 +: 8];
end
always @(posedge dut.ds.ss_mode) if (ss_st != 0) begin
    automatic integer regs = 0;
    #40us;
    sc_bad = 0;
    foreach (scv[w]) if (scv[w] != 0) begin
        automatic logic [31:0] q = sc_sram(w); automatic bit bad = 0;
        regs++;
        for (int b = 0; b < 4; b++) if (scv[w][b] && q[b*8 +: 8] !== scm[w][b*8 +: 8]) bad = 1;
        if (bad) begin sc_bad++; if (sc_bad < 6) $display("SSCOPY WRONG ARM%0d %h: copy %h, last write %h (bytes %b)", w >= 2048 ? 7 : 9, 32'h0400_0000 + 4 * (w % 2048), q, scm[w], scv[w]); end
    end
    $display("SSCOPY at the program's start: %0d register writes since the release, %0d registers, %0d copies wrong", sc_n, regs, sc_bad);
    if (ss_st == 1 && $value$plusargs("sscopy_out=%s", sc_f)) begin foreach (scm_in[w]) scm_in[w] = sc_sram(w); $writememh(sc_f, scm_in); end
    if ($test$plusargs("sscopy_stop")) $finish;
end
// (a load gives the copies the state's values: the writes before it no longer count. ss_ct: a save asked during the load, tb +ss_cut)
bit sc_cl = 0;
always @(negedge dut.ds.ss_mode) if ((ss_st == 2 || ss_ct && !sc_cl) && dut.ds.u_ss.isl == (ss_st == 2)) begin sc_cl = 1; foreach (scv[i]) scv[i] = 0; end
always @(negedge dut.ds.ss_mode) if (ss_st == 2 && $value$plusargs("sscopy_in=%s", sc_f)) begin
    automatic integer d = 0;
    $readmemh(sc_f, scm_in);
    foreach (scm_in[w]) if (sc_sram(w) !== scm_in[w]) begin d++; if (d < 6) $display("SSCOPY LOAD word %h: %h, saved %h", w, sc_sram(w), scm_in[w]); end
    $display("SSCOPY after the load: %0d of 4096 words differ from the save's", d);
end
// +sscopy_quit=N: the run ends N video frames after the save's or load's answer
integer sc_quit = -1, sc_end = -1; initial void'($value$plusargs("sscopy_quit=%d", sc_quit));
always @(posedge dut.clk_sys) if (sc_quit >= 0 && ss_st == 3) begin
    if (sc_end < 0) sc_end = v_frames + sc_quit;
    else if (v_frames >= sc_end) begin $display("SSCOPY run ends at video frame %0d", v_frames); $finish; end
end
// What the machine did as the save began (SS_Q; from the trap, the VBlank, to the save mode): kept writes that met a full queue
// in the 2,000 clocks before the trap and after it, the queue at both moments, the DMA channels enabled / running, DMA's
// kept writes. Counted at the first trap whose program goes on to the save mode (each trap starts the counts again)
integer scq_f = 0, scq_a = 0, scq_w = 0, scq_x = 0, scq_t = 0, scq_v = 0; logic [5:0] scq_l; logic [7:0] scq_en, scq_rn, scq_or; bit scq_td = 0; bit [1999:0] scq_h = 0;
always @(posedge dut.clk_sys) if (ss_st != 0) begin
    automatic logic [5:0] l = dut.ds.u_fab.sq_w - dut.ds.u_fab.sq_r;
    automatic bit f = dut.ds.u_fab.sq_ev && !dut.ds.u_fab.sq_ok;
    scq_td <= dut.ds.u_ss.trap; scq_h <= {scq_h[1998:0], f};
    if (dut.ds.u_ss.trap && !scq_td) begin
        scq_f = $countones(scq_h); scq_a = 0; scq_w = 0; scq_x = 0; scq_t = 0; scq_l = l; scq_en = dut.ds.u_sys.u_dma.en; scq_rn = dut.ds.u_sys.u_dma.run; scq_or = 0; scq_v = v_frames;
    end else if (dut.ds.u_ss.trap && !dut.ds.ss_mode) begin
        scq_t++; scq_a += f; if (l > scq_x) scq_x = l; scq_or |= dut.ds.u_sys.u_dma.run;
        if (dut.ds.u_sys.u_dma.m_req && dut.ds.u_sys.u_dma.m_ack) scq_w++;
    end
end
always @(posedge dut.ds.ss_mode) if (ss_st != 0)
    $display("SSCOPY the trap, video frame %0d: the queue held %0d of 32, a kept write waited for room in %0d of the 2000 clocks before and %0d after (at most %0d queued); DMA channels on %b, running %b, run before the save mode %b (%0d answers); save mode %0d clocks later: queue %0d, channels on %b, running %b",
             scq_v, scq_l, scq_f, scq_a, scq_x, scq_en, scq_rn, scq_or, scq_w, scq_t, dut.ds.u_fab.sq_w - dut.ds.u_fab.sq_r, dut.ds.u_sys.u_dma.en, dut.ds.u_sys.u_dma.run);
// Totals from the release to the save mode, so that a right save cannot come from an idle bus: DMA writes into registers by CPU,
// kept writes, copies through SS_Q's queue, clocks a kept write waited for room, the fullest queue. SSCOPY LOAD-ON-THE-BUS says
// WEAK when no DMA wrote registers in the trap's own video line or, with SS_Q, when the queue was never full
integer sct_d9 = 0, sct_d7 = 0, sct_k = 0, sct_p = 0, sct_f = 0, sct_x = 0, sct_near = 0; bit [4259:0] sct_h = 0;
always @(posedge dut.clk_sys) if (ss_st != 0 && imp_frame >= 0 && !dut.ds.ss_mode) begin
    automatic logic [5:0] l = dut.ds.u_fab.sq_w - dut.ds.u_fab.sq_r;
    automatic bit d = dut.ds.u_sys.u_dma.m_req && dut.ds.u_sys.u_dma.m_ack && (dut.ds.u_sys.u_dma.m_we ? dut.ds.u_sys.u_dma.m_addr[31:24] == 8'h04 : dut.ds.u_sys.u_dma.m_unit && dut.ds.u_sys.u_dma.m_dst[31:24] == 8'h04);
    if (d) begin if (dut.ds.u_sys.u_dma.m_cpu) sct_d7++; else sct_d9++; end
    sct_h <= {sct_h[4258:0], d}; if (dut.ds.u_ss.trap && !scq_td) sct_near = $countones(sct_h);
    sct_k += dut.ds.u_fab.sq_ev && dut.ds.u_fab.sq_ok; sct_p += dut.ds.u_fab.sq_mv; sct_f += dut.ds.u_fab.sq_ev && !dut.ds.u_fab.sq_ok; if (l > sct_x) sct_x = l;
end
always @(posedge dut.ds.ss_mode) if (ss_st != 0)
    $display("SSCOPY LOAD-ON-THE-BUS %s: DMA writes into registers ARM9 %0d, ARM7 %0d (%0d in the line before the trap); kept writes %0d, copies queued %0d, at most %0d of 32 queued, %0d clocks waited for room",
             sct_near == 0 || sct_d9 == 0 || sct_d7 == 0 || dut.ds.u_fab.SS_Q != 0 && sct_x < 32 ? "WEAK" : "ok", sct_d9, sct_d7, sct_near, sct_k, sct_p, sct_x, sct_f);
