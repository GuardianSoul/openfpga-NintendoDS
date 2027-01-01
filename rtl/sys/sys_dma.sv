// The eight DS DMA channels (ARM9 0..3, ARM7 0..3) in one engine, after
// melonDS DMA.cpp (WriteCnt, Start, Run9/Run7) and NDS::CheckDMAs/StopDMAs.
//
// The CPU-visible registers (SAD, DAD, CNT, the fill words) live in
// nds_sys's register RAM, which this engine reads through a granted port
// (CPU reads first). The working state lives in a RAM of its own, 8 words:
//   {chunk[6:0], remaining[20:0]} | DAD[27:3] | SAD[27:3]
// in 10-bit lanes; the addresses' bits 2-0 are in a small table of their
// own beside it, with the latched address controls.
// written by the engine only. CNT reads take bit 31 from the enable flop.
// k = cpu*4 + channel. Flops per channel: enable, start mode, the address
// controls latched at the enable edge, and running / in-progress / resume.
//
// The engine loads one channel (CNT with the working word, then SAD/DAD),
// runs read/write units on the memory port, and writes the working word back
// when the channel finishes, ends a 112-word GX FIFO chunk, or is preempted
// at a unit boundary by a higher-priority channel (lower number on the same
// CPU; any ARM9 channel before any ARM7 channel). One unit is a read and a
// write, each held until m_ack: the cycle timing of a transfer is the memory
// port's, which applies the DS wait states (melonDS UnitTimings).
//
// The enable edge latches SAD/DAD into the working word as melonDS does: the
// CNT write's cycle leaves the register RAM's read port free, so SAD/DAD are
// read then and written to the work RAM in the next cycle, ahead of any
// engine save. The CPU never writes the work RAM, so the copy always has its
// slot.
// The engine does not load a channel while a copy is in flight.
//
// One adder steps the addresses: the memory address mux feeds it, and the
// sum goes back to the source after a read and to the destination after a
// write. Addresses are 28 bits (GBATEK's DMAxSAD/DAD; melonDS keeps 32).
//
// CNT takes 16-bit halves and words (melonDS ignores byte writes to CNT; so
// does this); nds_sys applies the same rule to its copy.
module sys_dma #(
    // FAST (docs/phase2-integration.md "DMA_FAST"): an ARM9 32-bit unit from
    // main RAM to I/O (not the timers), palette, VRAM or OAM is one request
    // (m_unit, with m_dst): the fabric reads and writes in one grant and acks
    // once. 0: every unit as a read and a write, as before
    parameter bit FAST = 0,
    // FILL1: a run whose fixed source is a DMA fill word (0x040000E0..EF) reads it once and then only writes:
    // nothing can change the word during the run (the CPU's bus waits for its whole DMA, R129), so each unit's
    // read gave the same value. A preempted run reads it again when it resumes. (Burnout's menu clears 2 x 48 KiB
    // of BG with 16-bit fills every VBlank: a read and a write request a unit, 7.2 system cycles against ~2)
    parameter bit FILL1 = 0,
    // UALL (with FAST; plan-next 16.15, nds_fabric DMA_UALL): every ARM9 unit with a DS-measured route is one
    // request: 16-bit too, and sources main RAM (any direction), shared WRAM, I/O (not a FILL1 run), palette, VRAM
    // and OAM, to FAST's destinations, or to main RAM from a source that isn't main RAM. The ARM7's units, main->main
    // (DMA_PMM's floor), the GBA slot and the BIOS keep the read and the write apart. 0: FAST's units only
    parameter bit UALL = 0,
    // PAIR (with UALL): two 16-bit units of an ARM9 run travel as one word: both addresses at a word boundary and
    // stepping up, two or more units left, from main RAM, palette, VRAM or OAM to palette, VRAM, OAM or main RAM (not
    // main->main, faster than the DS as it is), or a FILL1 run's writes (the halfword in both halves). Neither unit can
    // read what the other writes (a destination 2 bytes from the source is never at a word boundary with it). m_pair
    // tells the fabric, whose pace charges two units (DMA_PACE). A run's odd unit, or one that starts at an odd
    // halfword, goes alone. 0: every 16-bit unit alone
    parameter bit PAIR = 0,
    // HBA: the HBlank DMA's pulse (trig9[2]) comes when the line's 2D jobs are done (nds_disp HBD), often in the next line, and
    // starts only channels enabled before that HBlank. One enabled since (hb_wait up: line 191's pulse against the table the
    // VBlank handler just armed) skips it and starts at the next HBlank, as on the DS. 0: whichever is enabled at the pulse
    parameter bit HBA = 0,
    // RDL: the count's decrement as a plain carry chain, without u_rd's DSP block (about 10 ALMs in its place): the same
    // value in the same clock. It goes to e_rem only; rem_last does not take it
    parameter bit RDL = 0,
    // HBM: an ARM9 channel in HBlank mode whose destination, as latched when it is enabled, is palette, VRAM or OAM starts on
    // trig9_hbm; every other one on trig9[2]. (nds_disp holds the first kind until the line's BG jobs are done; the second,
    // into registers, must be done before the DS's latch point for BGxX/BGxY and WIN0H.) 0: all on trig9[2]
    parameter bit HBM = 0,
    // RST: a channel that is enabled starts a new run with CNT's count (R430). 0: one stopped in the middle of a run (a GX FIFO DMA between
    // two of its chunks, its enable bit cleared by the CPU) kept the old run's rest and took only the new addresses
    parameter bit RST = 0,
    // CLR: a CPU's write of 0 to CNT in the clock of the channel's start or just after it, before the engine has read CNT, ends the run there. 0: the
    // engine took that 0 for a count, 2,097,152 units (sim/ds/dma_engine/chan.sh; NDS_MiSTer 1604cd0651 keeps the old CNT for it). A stop that
    // leaves the count in CNT (the SDK's) runs as before: on the DS the transfer is over by then
    parameter bit CLR = 0,
    // NXT: a channel that follows another one (its end, or a break-in) is picked and its CNT read in the clock the old one is saved, and SAD/DAD are
    // read again only for a reload: 2 clocks from the last unit to the next channel's first, 3 with a reload, for 6 (the DS: none, R433). The start of
    // a DMA on its own keeps its clocks (8 cycles, the DS 9)
    parameter bit NXT = 0,
    // P7F: a DMA of each CPU, both with an address in main RAM: EXMEMCNT bit 15 (prio7) says whose units go first, at every unit (R432); where both
    // start in one clock with nothing running, one unit of the ARM7's goes before that (R433: its access is there a cycle sooner). The rule and `um`
    // are NDS_MiSTer's (1604cd0651, sys_dma.sv). Others as before: the ARM9's first. 0: the ARM9's always first
    parameter bit P7F = 0,
    // HBN: an ARM9 HBlank channel into main RAM or WRAM, not from VRAM, starts on trig9_now, at the HBlank itself (the DS: 1,605 of the line; the
    // held pulse, trig9[2], comes at 2,087 and later). The 2D engine reads neither. VRAM as a source keeps the held pulse (the capture writes line y
    // after its HBlank here), and so does a channel behind a lower one that waits for it (its order, and what that one reads, stay)
    parameter bit HBN = 0,
    // LQ (with HBM; nds_disp LQ): trig9[2] comes right behind the HBlank, trig9_hbm once the line is drawn, which may be some lines later. So the channels out
    // of VRAM (captured lines) belong to trig9_hbm too. It starts none with repeat that wasn't on, as one of that kind, at the last HBlank, and none that was
    // enabled anew in a vertical blank in which pulses of the picture were still to come (hb_wait): hb_new. (Where two lines are late, one enabled in the
    // picture can start a line early. One without repeat always starts with the next pulse: a handler sets it again on every line.) A channel into main RAM
    // behind a lower HBlank channel starts with trig9_hbm as well: hbn_w, it owes a start. If it still does at the next HBlank (a line that is late), it
    // starts there: once for each HBlank, whatever becomes of the lower one. m_run: a channel of the late kind works; one that waits for a lower channel
    // doesn't count. m_pend: the next late pulse would be lost on a channel that still works or waits. HBA has no effect with LQ
    parameter bit LQ = 0,
    // RUN: m_sfix and m_dfix say of each address that it does not count up, fixed or down: main RAM then opens a row for every unit (dstrip2 on a DS,
    // 2026-12-31). 0: m_sfix a fixed source only, m_dfix 0
    parameter bit RUN = 0,
    // OPN: a run of the ARM9's out of main RAM into palette, VRAM or OAM waits OPN clocks before its first unit, at every start and every change of channel:
    // the DS's main RAM opens a row for it (dstrip2: one word 34 cycles where one from VRAM takes 32; the next channel 5 cycles later than its units say).
    // 0: none. Not into the I/O registers, where short runs already take the DS's time (dma-gxword-20261230)
    parameter integer OPN = 0
) (
    input  logic        clk,
    input  logic        rst,
    // CNT writes, decoded by nds_sys
    input  logic        cnt_we,     // a 16/32-bit CNT write (melonDS's sizes)
    input  logic        cpu,
    input  logic [1:0]  ch,
    input  logic [3:0]  be,
    input  logic [31:0] wdata,
    output logic [7:0]  en_q,       // enables, for CNT bit 31 on reads
    // nds_sys's register RAM: {cpu, 00, ch} = {DAD, SAD}, {cpu, 01, ch} = {FILL, CNT}
    input  logic        reg_gnt,    // the read port is free this cycle
    output logic [4:0]  reg_raddr,
    input  logic [63:0] reg_rd,     // the cycle after the read
    // start and stop events
    input  logic [7:1]  trig9,      // pulses: 1 VBlank, 2 HBlank, 3 display start,
                                    // 4 main-memory display, 5 DS card, 6 GBA slot
    input  logic        hb_wait,    // HBA: the pulse (trig9[2]) of a passed HBlank is still to come
    input  logic        trig9_hbm,  // HBM: the HBlank pulse for destinations in palette, VRAM and OAM (0: ignored)
    input  logic        trig9_now,  // HBN: a pulse at the HBlank (0: ignored)
    output logic        m_run, m_pend,      // LQ
    input  logic        prio7,      // P7F: EXMEMCNT bit 15, the ARM7 goes first in main RAM (0: ignored)
    input  logic        gx_low,     // level: GX FIFO under half full (mode 7)
    input  logic [7:1]  stop9,      // pulses: clear enables in that mode (3, 4)
    input  logic [3:1]  trig7,      // pulses: 1 VBlank, 2 DS card, 3 wifi/GBA slot
    // memory port: request held until ack; 16-bit data in [15:0]
    output logic        m_req,
    output logic        m_we,
    output logic        m_cpu,
    output logic        m_size32,
    output logic [31:0] m_addr,
    output logic [31:0] m_src,      // the source address register (m_addr whenever !m_we): nds_fabric's DMA hit test
    output logic        m_unit,     // FAST: m_addr is the source, m_dst the destination, one ack for both
    output logic [31:0] m_dst,
    output logic        m_sfix,     // the run reads one address (the source control's "fixed"): for nds_fabric's pace
    output logic        m_dfix,     // RUN: the destination does not count up
    output logic        m_pair,     // PAIR: the request is two 16-bit units (m_size32 is set)
    output logic [1:0]  m_ln,       // the 32-byte lines the run still reaches after this unit's (3: three or more); main-RAM sources stepping up
    output logic        m_more,     // FAST: the run reads past this unit's 16-byte quad (the fabric may read ahead)
    output logic [31:0] m_wdata,
    input  logic        m_ack,
    input  logic [31:0] m_rdata,
    output logic [1:0]  busy,       // a channel of that CPU is running: stall it
    output logic        hb_run,     // an ARM9 channel in HBlank mode is running: from the clock after its trigger to the save after its last ack (also while preempted)
    output logic [3:0]  irq9,
    output logic [3:0]  irq7,
    output logic [7:0]  dbg_run,    // per-channel running (test bench)
    output logic        lat_lost    // simulation check: an edge copy was dropped
);
    // ---- per-channel flops
    logic [7:0] en, run, inprog, resume;
    logic [2:0] mode [8];

    wire [2:0] k = {cpu, ch};
    logic [2:0] ek;                 // the engine's channel

    // ---- the work RAM
    logic [2:0]  work_wa;
    logic [79:0] work_rd, work_wd;
    logic        work_we;
    // the work row: {2'b0, chunk[6:0], remaining[20:0] | DAD[27:3], SAD[27:3]} in eight 10-bit lanes (two x40 M10Ks
    // with their byte enables): the enable edge's copy writes lanes 0-4 only, so the channel's progress stays as the
    // last engine save left it (the copy used to read it back and write it again)
    // a second small row a channel beside it, in an MLAB: {the latched address controls (DAD, SAD), DAD[2:0],
    // SAD[2:0]}. Written with the work row; read a clock after the address, as it is
    logic [9:0]  side [0:7] /* synthesis ramstyle = "MLAB, no_rw_check" */;
    logic [9:0]  side_q;
    logic [1:0]  e_dctl, e_sctl;                // the loaded channel's controls

    logic [3:0] hb_new;             // HBA: enabled since the HBlank whose pulse is still to come
    wire rise = cnt_we && be[3] && wdata[31] && !en[k];
    assign en_q = en;
    wire [31:0] cnt_rd = reg_rd[31:0];          // CNT, when an {01,ch} read lands

    // (read at ek, or NXT's next channel, always: the read in an enable edge's clock lands in lr_v, where nothing takes it, rtag being 0)
    logic [2:0]  rk;
    logic [7:0]  work_le;                       // the write's lanes (0-3 always)
    sys_ram #(.AW(3), .W(40)) u_work0 (.clk, .we(work_we), .waddr(work_wa), .wdata(work_wd[39:0]),
        .raddr(rk), .rdata(work_rd[39:0]));
    sys_ram_l10 #(.AW(3)) u_work1 (.clk, .we(work_we), .be(work_le[7:4]), .waddr(work_wa), .wdata(work_wd[79:40]),
        .raddr(rk), .rdata(work_rd[79:40]));

    // the enable edge's SAD/DAD read was issued last cycle
    logic        lr_v;
    // the copy's row: k itself in lr_v, the clock after the CNT write, where nds_fabric holds the request's cpu and
    // address (S_WAIT; under its fabric-request multicycle in build_ds.sh)
`ifdef DMA_LRK_MUT
    logic [2:0]  lr_k;
    always_ff @(posedge clk) lr_k <= k ^ 3'd1;              // (mutant: the neighbour channel's row)
`else
    wire  [2:0]  lr_k = k;
`endif

    // HBM: the destination's kind, from the DAD the copy latches (lr_v); a pulse in that clock already sees it
    logic [3:0]  hbm_q;
`ifdef DMA_LQV_MUT
    wire         hbm_d = reg_rd[59:58] == 2'b01 && reg_rd[57:56] != 2'd0;       // (mutant: out of VRAM, before the line is captured)
`else
    wire         hbm_d = reg_rd[59:58] == 2'b01 && reg_rd[57:56] != 2'd0        // 0x05, 0x06, 0x07
                         || LQ && reg_rd[27:24] == 4'd6;
`endif
    logic [3:0]  hbm;
    always_comb begin
        hbm = hbm_q;
`ifndef DMA_HBM_LR_MUT
        if (!LQ && lr_v && !lr_k[2]) hbm[lr_k[1:0]] = hbm_d;                    // (LQ: hb_new keeps a new one from it)
`endif                                                                          // (mutant: a pulse in the copy's clock sees the old kind)
        if (!HBM) hbm = 4'd0;
    end
    always_ff @(posedge clk) if (rst || !HBM) hbm_q <= 4'd0; else if (lr_v && !lr_k[2]) hbm_q[lr_k[1:0]] <= hbm_d;

    // P7F: a channel with an address in main RAM; HBN: one that starts at the HBlank itself. Both as latched when it is enabled
    logic [7:0]  um;
    logic [3:0]  hbn, hbn_w;        // hbn_w: this line's start waits for the held pulse behind a lower channel
    always_ff @(posedge clk) begin
        if (rst || !P7F) um <= 8'd0; else if (lr_v) um[lr_k] <= reg_rd[59:56] == 4'd2 || reg_rd[27:24] == 4'd2;
        if (rst || !HBN) hbn <= 4'd0; else if (lr_v && !lr_k[2]) hbn[lr_k[1:0]] <= reg_rd[59:57] == 3'd1
`ifndef DMA_HBNV_MUT
            && reg_rd[27:24] != 4'd6                                            // (mutant: from VRAM too)
`endif
            ;
    end
    logic [3:0]  hbn_b;             // a lower HBlank channel waits for the held pulse
    always_comb begin
        hbn_b = 4'd0;
`ifndef DMA_HBNB_MUT                                                            // (mutant: the lower channel overtaken)
        for (int i = 1; i < 4; i++) hbn_b[i] = hbn_b[i-1] || en[i-1] && mode[i-1] == 3'd2 && !hbn[i-1];
`endif
    end

    // OPN: the channels that open a row, as latched when they are enabled
    logic [3:0]  uo;
    always_ff @(posedge clk) if (rst || OPN == 0) uo <= 4'd0; else if (lr_v && !lr_k[2]) uo[lr_k[1:0]] <= reg_rd[27:24] == 4'd2
`ifndef DMA_OPND_MUT
        && reg_rd[59:58] == 2'b01 && reg_rd[57:56] != 2'd0                      // (mutant: into every target)
`endif
        ;
    logic [4:0]  ow;                // its clocks

    // ---- engine
    typedef enum logic [2:0] {E_IDLE, E_RCNT, E_RSD, E_SETUP, E_MRD, E_MWR, E_SAVE, E_OPN} est_t;
    (* syn_encoding = "compact" *) est_t est;
    logic [31:0] e_cnt, e_src, e_dst, e_data;
    logic [20:0] e_rem;
    logic [6:0]  e_chunk;
    logic        e_res;             // the loaded channel resumes a preempted run
    logic [1:0]  e_why;             // save reason: 0 preempt, 1 GX chunk end, 2 finished
    logic        e_fv;              // FILL1: e_data holds the run's fill word
    // engine read landing: CNT and the work word in E_RSD, SAD/DAD in E_SETUP
    // (each read moves est on with it, so est tells which: rtag 1 / 3 before)
    logic        rtag;

    // the pick: ARM9 0..3, then ARM7 0..3; P7F: the ARM7's before the ARM9's by EXMEMCNT bit 15 and at a start together
    // (NXT, in the clock of the save: the engine's own channel is out of `run` already if it is at its end)
    logic [2:0] npick;
    logic       any, higher;        // higher: a channel that goes before ek is running
    logic [7:0] rc;
    logic [1:0] p9, p7;
    logic       two;                // P7F: nothing ran before the channels that wait now
    wire        a9 = |rc[3:0], a7 = |rc[7:4];
    wire        mm = P7F && um[{1'b0, p9}] && um[{1'b1, p7}];
    always_comb begin
        rc = run;
`ifdef DMA_NXTK_MUT
        if (NXT && est == E_SAVE) rc[ek] = 1'b0;                                // (mutant: nor if it gave way: a third one may go before both)
`endif
        p9 = 2'd0; p7 = 2'd0;
        for (int i = 3; i >= 0; i--) begin if (rc[i]) p9 = 2'(i); if (rc[4+i]) p7 = 2'(i); end
        any = a9 || a7;
`ifdef DMA_P7T_MUT
        npick = a9 && !(a7 && mm && prio7) ? {1'b0, p9} : {1'b1, p7};            // (mutant: no unit of the ARM7's first)
`else
        npick = a9 && !(a7 && mm && (prio7 || two)) ? {1'b0, p9} : {1'b1, p7};
`endif
        higher = 1'b0;
        for (int i = 0; i < 8; i++) if (run[i] && 3'(i) < ek
`ifndef DMA_P7H_MUT                                                             // (mutant: the ARM9's breaks in whatever the bit says)
            && !(P7F && prio7 && ek[2] && i < 4 && um[ek] && um[{1'b0, p9}])
`endif
            ) higher = 1'b1;
        if (P7F && prio7 && !ek[2] && a7 && um[ek] && um[{1'b1, p7}]) higher = 1'b1;
    end
    always_ff @(posedge clk) two <= P7F && (rst || run == 8'd0 || two && est == E_IDLE && (lr_v || rise));
    logic       e_nx;               // NXT: the change under way is from one channel to the next
    wire        nx_go = NXT && est == E_SAVE && !lr_v && any && npick != ek && reg_gnt && !rise;
    wire        nx_rl = e_res ? 1'b0 : cnt_rd[24:23] == 2'd3 || cnt_rd[22:21] == 2'd3;
    // (a CNT without its enable bit takes the long way, for CLR)
    wire        nx_sk = NXT && e_nx && est == E_RSD && rtag && !nx_rl && cnt_rd[31];
    assign rk = NXT && est == E_SAVE ? npick : ek;
`ifdef DMA_OPNN_MUT
    wire        op = OPN != 0 && !ek[2] && uo[ek[1:0]] && !e_nx;                // (mutant: not behind another channel)
`else
    wire        op = OPN != 0 && !ek[2] && uo[ek[1:0]];
`endif
    always_ff @(posedge clk) ow <= OPN == 0 || est != E_OPN ? 5'd1 : ow + 5'd1;

    // register RAM reads: the enable edge's SAD/DAD read, then the engine
    // (CNT with the work word, then SAD/DAD); nds_sys grants the port when
    // the CPU is not reading it
    wire eng_rgo = (est == E_RCNT || est == E_RSD && !nx_sk) && reg_gnt && !rise || nx_go;
    assign reg_raddr = rise ? {cpu, 2'b00, ch} : {rk[2], est == E_RCNT || NXT && est == E_SAVE ? 2'b01 : 2'b00, rk[1:0]};

    // work RAM write port: the edge copy, then the engine's save
    wire save_go = est == E_SAVE && !lr_v;
    assign work_we = lr_v || save_go;
    assign work_wa = lr_v ? lr_k : ek;
`ifdef DMA_PBE_MUT
    assign work_le = 8'hFF;                     // (mutant: the copy writes the engine's progress into the row)
`else
    assign work_le = lr_v ? 8'h1F : 8'hFF;      // the copy: the addresses' lanes only
`endif
    always_ff @(posedge clk) begin
        if (work_we) side[work_wa] <= side_wd;
        side_q <= side[rk];
    end
    // the copy's {DAD, SAD} controls from the CNT write's data, which nds_fabric holds in S_WAIT, the clock after
    // its io_req (lr_v: nds_io acks D_SYS then)
`ifdef DMA_LRCTL_MUT
    logic [3:0] lr_ctl;
    always_ff @(posedge clk) lr_ctl <= wdata[24:21];
    wire  [3:0] wctl = lr_ctl ^ 4'b0001;                    // (mutant: SAD's control bit 0 flipped)
`else
    wire  [3:0] wctl = wdata[24:21];
`endif
    wire [9:0]  side_wd  = {lr_v ? {wctl[1:0], wctl[3:2]} : {e_dctl, e_sctl},
                            lr_v ? {reg_rd[34:32], reg_rd[2:0]} : {e_dst[2:0], e_src[2:0]}};
    assign work_wd = {2'b0, e_chunk, e_rem, lr_v ? {reg_rd[59:35], reg_rd[27:3]} : {e_dst[27:3], e_src[27:3]}};

`ifndef SYNTHESIS
    always_ff @(posedge clk)
        if (!rst && lr_v && rise)
            $error("sys_dma: an enable edge in the copy's clock (the fabric holds a request's address there)");
    logic [2:0] lr_ks;
    always_ff @(posedge clk) begin
        lr_ks <= k;
        if (!rst && lr_v && lr_ks != k) $error("sys_dma: the CNT write's channel changed in the clock after it");
    end
`endif
    assign lat_lost = 1'b0;          // kept for the bench; the copy can no longer be lost


    // setup values (from the CNT RAM as it is read)
    wire        e_cpu   = ek[2];
    wire [20:0] cmask   = !e_cpu ? 21'h1F_FFFF : ek[1:0] == 2'd3 ? 21'h00_FFFF : 21'h00_3FFF;
    // a count of 0 means cmask + 1 units: the remaining count is kept masked
    // and the run ends when its masked decrement reaches 0, so 0 wraps there
    wire [20:0] count   = cnt_rd[20:0] & cmask;
    // (an ARM7 channel's mode is {0, CNT 29:28}: its bit 2 is never read, so it
    // goes; gx reads the ARM9 row of ek's number)
`ifdef DMA_MODE7_MUT
    wire        gx      = mode[{1'b0, ek[1:0]}] == 3'd7;   // (mutant: an ARM7 channel with ARM9's gx)
`else
    wire        gx      = !e_cpu && mode[{1'b0, ek[1:0]}] == 3'd7;
`endif
    wire        s32     = e_cnt[26];            // the run's unit size
    wire        pr;                             // PAIR: this request is two 16-bit units
    wire        sz32    = s32 || pr;            // the request's size
    // FAST: the unit as one request (main RAM to I/O but the timers, palette,
    // VRAM or OAM, 32-bit, ARM9)
    wire        u_dst   = e_dst[31:24] == 8'h05 || e_dst[31:24] == 8'h06 || e_dst[31:24] == 8'h07
                       || (e_dst[31:24] == 8'h04 && !(e_dst[23:12] == 12'd0 && e_dst[11:4] == 8'h10));
    wire        s_main  = e_src[31:24] == 8'h02;
    wire        s_fill  = FILL1 && e_sctl == 2'd2 && e_src[27:4] == 24'h40000E;
    wire        u_src   = s_main || e_src[31:24] == 8'h03 || (e_src[31:24] == 8'h04 && !s_fill)
                       || e_src[31:24] == 8'h05 || e_src[31:24] == 8'h06 || e_src[31:24] == 8'h07;
    wire        unit    = !UALL ? FAST && !e_cpu && sz32 && s_main && e_sctl == 2'd0 && u_dst
                                : FAST && !e_cpu && u_src && (u_dst || (e_dst[31:24] == 8'h02 && !s_main));
    // PAIR: (e_rem == 1 is the odd unit at the end)
    wire        rem_1   = (e_rem & cmask) == 21'd1;
    wire        r_dst   = (e_dst[31:24] == 8'h02 && !s_main) || e_dst[31:24] == 8'h05 || e_dst[31:24] == 8'h06 || e_dst[31:24] == 8'h07;
    wire        r_src   = s_main || e_src[31:24] == 8'h05 || e_src[31:24] == 8'h06 || e_src[31:24] == 8'h07;
    wire        pr_src  = est == E_MWR ? s_fill && e_fv : r_src && e_sctl == 2'd0 && !e_src[1];
`ifdef DMA_PAIR_MUT
    assign      pr      = PAIR && UALL && !e_cpu && !s32 && !gx && pr_src && r_dst && e_dctl == 2'd0 && !rem_1;       // (mutant: an odd destination halfword paired)
`elsif DMA_PAIR1_MUT
    assign      pr      = PAIR && UALL && !e_cpu && !s32 && !gx && pr_src && r_dst && e_dctl == 2'd0 && !e_dst[1];    // (mutant: the odd last unit paired)
`else
    assign      pr      = PAIR && UALL && !e_cpu && !s32 && !gx && pr_src && r_dst && e_dctl == 2'd0 && !e_dst[1] && !rem_1;
`endif
    // the addresses' steps, each by its own control: a plain read steps the source as a unit does, a write the destination; 4 or 2 bytes
    // (sz32), down (control 1), not at all (2), up. The word address (bits 27:2) goes by one word at most: always by one for a 32-bit
    // request, for a 16-bit one when bit 1 wraps. So the word addresses' next values come from the registers alone, and the request's
    // size, which PAIR takes from both addresses' regions and the count, only says whether they are taken, at the registers' enables
    // (NDSPlay082, #4510 1asR: e_src -> r_dst -> m_pair -> m_size32 -> the step -> the DSP block -> e_dst -0.710 ns, 21 ends)
    wire        s_dn    = e_sctl == 2'd1, s_mv = e_sctl != 2'd2;
    wire        d_dn    = e_dctl == 2'd1, d_mv = e_dctl != 2'd2;
`ifdef DMA_STEP_MUT
    wire        s_go    = s_mv && (sz32 || e_src[1]);                                 // (mutant: a halfword's step down borrows as one up carries)
`else
    wire        s_go    = s_mv && (sz32 || (e_src[1] ^ s_dn));
`endif
    wire        d_go    = d_mv && (sz32 || (e_dst[1] ^ d_dn));
    // their low 17 bits in one DSP block (nds_dsp_add2), the high 9 take the carry and the step's sign
    wire [17:0] sw_lo, dw_lo;
    nds_dsp_add2 #(.W0(17), .W1(17)) u_sd (.a0(e_src[18:2]), .b0({{16{s_dn}}, 1'b1}), .s0(sw_lo), .a1(e_dst[18:2]), .b1({{16{d_dn}}, 1'b1}), .s1(dw_lo));
`ifdef DMA_SD_MUT
    wire [27:2] sword   = {e_src[27:19] + {9{s_dn}}, sw_lo[16:0]};                    // (mutant: the low part's carry dropped)
`else
    wire [27:2] sword   = {e_src[27:19] + {9{s_dn}} + {8'd0, sw_lo[17]}, sw_lo[16:0]};
`endif
    wire [27:2] dword   = {e_dst[27:19] + {9{d_dn}} + {8'd0, dw_lo[17]}, dw_lo[16:0]};
    // the count less one (21 bits): its low 18 bits in a DSP block (nds_dsp_add; D1: blocks freed in gpu2d_bg), the
    // high 3 less the low part's borrow (no carry out of e_rem[17:0] + 0x3FFFF exactly when e_rem[17:0] is 0)
    wire  [20:0] rem_m1;
    // RDL: the row's count (rtag: a read has landed, no unit is out then) takes the same adder, as a sum with one side 0, so e_rem has no cell
    // behind it: a resumed or running channel's from the work RAM, else CNT's
    wire         rem_wk  = e_res || inprog[ek];
    generate if (RDL) begin : g_rdl
        wire [20:0] ra = rtag ? work_rd[70:50] & {21{rem_wk}} : e_rem;
`ifdef DMA_REMA_MUT
        wire [20:0] rb = rtag ? cnt_rd[20:0] : {20'hFFFFF, !pr};              // (mutant: a resumed count plus CNT's)
`else
        wire [20:0] rb = rtag ? cnt_rd[20:0] & {21{!rem_wk}} : {20'hFFFFF, !pr};
`endif
`ifdef DMA_RDL_MUT
        assign rem_m1 = {ra[20:18] + rb[20:18], ra[17:0] + rb[17:0]};         // (mutant: no borrow into the high 3 bits)
`else
        assign rem_m1 = ra + rb;                                              // (less 1; a pair: less 2)
`endif
    end else begin : g_rdd
        logic [18:0] rd_s;
        nds_dsp_add #(.W(18)) u_rd (.clk, .a(e_rem[17:0]), .b(pr ? 18'h3FFFE : 18'h3FFFF), .s(rd_s));
`ifdef DMA_D1_MUT
        assign      rem_m1  = {e_rem[20:18] - {2'd0, rd_s[18]}, rd_s[17:0]};   // (mutant: the borrow inverted)
`else
        assign      rem_m1  = {e_rem[20:18] - {2'd0, !rd_s[18]}, rd_s[17:0]};
`endif
    end endgenerate
    wire [20:0] rem_dec = rem_m1 & (RDL ? cmask | {21{rtag && rem_wk}} : cmask);      // (the work RAM's count is taken as it is)
    wire [20:0] rem_row = RDL ? rem_dec : inprog[ek] ? work_rd[70:50] : count;        // the row's count, unless e_res
    wire [6:0]  chk_dec = e_chunk - 7'd1;
    // the last unit and the chunk's last, from the registers, not from the decrements: (x - 1) & (2^k - 1) == 0 exactly
    // when x & (2^k - 1) == 1 (rel15 #2721 7asR: e_rem -> the DSP's decrement -> rem_dec == 0 -> est -0.405 ns)
`ifdef DMA_REM1_MUT
    wire        rem_last = (e_rem & cmask) == 21'd2;   // (mutant: one unit early)
`else
    wire        rem_last = pr ? (e_rem & cmask) == 21'd2 : rem_1;
`endif
    wire        chk_last = e_chunk == 7'd1;
    // synthesis translate_off
    always @(posedge clk) if ((!(RDL && rtag) && rem_last !== (rem_dec == 21'd0)) || chk_last !== (chk_dec == 7'd0))
        $display("sys_dma: ERROR: rem_last %b / chk_last %b differ from the decrements at %0t", rem_last, chk_last, $time);
    // synthesis translate_on

    assign m_unit   = est == E_MRD && unit;
    assign m_dst    = e_dst;
`ifdef DMA_RUN_MUT
    assign m_sfix   = e_sctl == 2'd2;                                           // (mutant: down as up)
    assign m_dfix   = RUN && e_dctl == 2'd2;
`else
    assign m_sfix   = e_sctl == 2'd2 || RUN && s_dn;
    assign m_dfix   = RUN && (d_dn || !d_mv);
`endif
    assign m_pair   = pr;
    // units left after this one reach the next quad: e_rem > 4 - word (0: a full count)
    // (UALL: only an incrementing main-RAM source reads ahead)
    assign m_more   = (!UALL || (s_main && e_sctl == 2'd0))
                   && (e_rem[2:0] == 3'd0 || e_rem[20:3] != 18'd0 || e_rem[2:0] > 3'd4 - {1'b0, e_src[3:2]});
    // the run's last byte, counted from the start of this unit's line (0 or 128 units and more: past three lines)
    wire        ln_big = (e_rem & cmask) == 21'd0 || (e_rem[20:7] & cmask[20:7]) != 14'd0;
    wire [9:0]  ln_end = {5'd0, e_src[4:0]} + (sz32 ? {1'b0, e_rem[6:0], 2'b00} : {2'b00, e_rem[6:0], 1'b0}) - 10'd1;
    assign m_ln     = !(s_main && e_sctl == 2'd0) ? 2'd0 : ln_big || ln_end[9:7] != 3'd0 ? 2'd3 : ln_end[6:5];
    assign m_req    = est == E_MRD || est == E_MWR;
    assign m_we     = est == E_MWR;
    assign m_cpu    = e_cpu;
    assign m_size32 = sz32;
    assign m_addr   = est == E_MWR ? e_dst : e_src;
    assign m_src    = e_src;
    assign m_wdata  = s32 ? e_data : {e_data[15:0], e_data[15:0]};

    // the finish IRQ: one pulse flag for the engine's channel ek. E_SAVE's
    // finish goes to E_IDLE, which picks a new channel a clock later at the
    // earliest, so ek still names the finished channel while the pulse is out (NXT: fk does)
    logic       fin_v;
    logic [2:0] fk;
    always_ff @(posedge clk) fk <= NXT ? ek : 3'd0;
`ifdef DMA_NXTF_MUT
    wire  [2:0] fin_k = ek;                                                     // (mutant: the next channel's interrupt)
`else
    wire  [2:0] fin_k = NXT ? fk : ek;
`endif
    always_ff @(posedge clk) begin
        fin_v <= 1'b0;
        if (rst) begin
            en <= '0; run <= '0; inprog <= '0; resume <= '0;
            for (int i = 0; i < 8; i++) begin mode[i] <= '0; end
            est <= E_IDLE; lr_v <= 1'b0; rtag <= 1'b0; hb_new <= 4'd0; e_nx <= 1'b0; hbn_w <= 4'd0;
        end else begin
            // engine reads land the cycle after they are issued, straight into
            // the working registers: first CNT and the work word (Start()'s
            // count rules), then SAD/DAD for the reload address modes
            rtag <= eng_rgo;
`ifdef DMA_RTAG_MUT
            case ({rtag, est == E_SETUP || est == E_RSD})   // (mutant: E_RSD's landing taken as SAD/DAD too)
`else
            case ({rtag, est == E_SETUP})   // (a state test, so est stays a state machine: one-hot)
`endif
                2'b10: begin
                    e_cnt <= cnt_rd;
                    {e_dctl, e_sctl} <= side_q[9:6];
                    e_src <= {4'd0, work_rd[24:0], side_q[2:0]};
                    e_dst <= {4'd0, work_rd[49:25], side_q[5:3]};
                    if (e_res) begin
                        e_rem <= RDL ? rem_dec : work_rd[70:50]; e_chunk <= work_rd[77:71];
                    end else begin
                        e_rem   <= rem_row;
                        e_chunk <= (gx && (rem_row > 21'd112 || rem_row == 21'd0)) ? 7'd112 : rem_row[6:0];
                        inprog[ek] <= 1'b1;
                    end
                end
                2'b11: begin
                    if (!e_res && e_cnt[24:23] == 2'd3) e_src <= {4'd0, reg_rd[27:0]};
                    if (!e_res && e_cnt[22:21] == 2'd3) e_dst <= {4'd0, reg_rd[59:32]};
                end
                default: ;
            endcase

            lr_v <= rise;

            // starts (a running channel ignores them, as melonDS's Start does);
            // the engine's updates below override them in the cycle it ends a run
            for (int i = 0; i < 8; i++) begin
                logic t;
`ifdef DMA_HBM_MUT
                if (i < 4) t = mode[i] == 3'd7 ? gx_low : HBM && mode[i] == 3'd2 ? trig9_hbm : mode[i] != 3'd0 && trig9[mode[i]];   // (mutant: registers too)
`else
                if (i < 4) t = mode[i] == 3'd7 ? gx_low : HBM && mode[i] == 3'd2 && hbm[i[1:0]] ? trig9_hbm : mode[i] != 3'd0 && trig9[mode[i]];
`endif
                else       t = mode[i][1:0] != 2'd0 && trig7[mode[i][1:0]];
                if ((LQ ? hbm[i[1:0]] : HBA) && i < 4 && mode[i] == 3'd2 && hb_new[i[1:0]]) t = 1'b0;
                if (HBN && i < 4 && mode[i] == 3'd2 && hbn[i[1:0]]) begin
`ifdef DMA_LQN_MUT
                    t = trig9_now && !hbn_b[i[1:0]] || (LQ ? trig9_hbm : trig9[2]) && hbn_w[i[1:0]];     // (mutant: a start still owed is forgotten)
`else
                    t = trig9_now && (!hbn_b[i[1:0]] || LQ && hbn_w[i[1:0]]) || (LQ ? trig9_hbm : trig9[2]) && hbn_w[i[1:0]];
`endif
`ifdef DMA_LQ2_MUT
                    if (trig9_now) hbn_w[i[1:0]] <= en[i] && hbn_b[i[1:0]];                                     // (mutant: one owed is lost where the lower channel is gone)
`else
                    if (trig9_now) hbn_w[i[1:0]] <= en[i] && (hbn_b[i[1:0]] || LQ && hbn_w[i[1:0]]);            // (LQ: one owed and this line's own: the second waits on)
`endif
                    else if (LQ ? trig9_hbm && !run[i] : trig9[2]) hbn_w[i[1:0]] <= 1'b0;                       // (LQ: the pulse right behind the HBlank finds it at work with the one owed)
                end
                if (en[i] && t) run[i] <= 1'b1;
                if (i < 4 && mode[i] != 3'd0 && stop9[mode[i]]) en[i] <= 1'b0;
            end

            if (!LQ && trig9[2]) hb_new <= 4'd0;        // (an enable in this clock sets it again, below: a new line's pulse may already wait)
`ifndef DMA_LQE_MUT                                                             // (mutant: a late pulse starts one enabled behind its HBlank)
            if (LQ && trig9_now) for (int i = 0; i < 4; i++) hb_new[i] <= !(en[i] && mode[i] == 3'd2 && hbm[i]);
`else
            if (LQ && trig9_now) hb_new <= 4'd0;
`endif

            unique case (est)
                E_IDLE: if (any && !lr_v && !rise) begin ek <= npick; e_res <= resume[npick]; est <= E_RCNT; e_nx <= 1'b0; end
                E_RCNT:  if (eng_rgo) est <= E_RSD;
                E_RSD:   if (nx_sk) begin resume[ek] <= 1'b0; e_fv <= 1'b0; est <= op ? E_OPN : E_MRD; end
                         else if (eng_rgo) est <= E_SETUP;
                E_SETUP: if (!rtag || NXT && e_nx) begin
                    resume[ek] <= 1'b0;
                    e_fv <= 1'b0;
                    est <= op ? E_OPN : E_MRD;
`ifdef DMA_CLR_MUT
                    if (CLR && e_rem == 21'd0) begin e_why <= 2'd2; est <= E_SAVE; end                  // (mutant: a full count dropped too)
`else
                    if (CLR && !e_cnt[31] && e_rem == 21'd0) begin e_why <= 2'd2; est <= E_SAVE; end
`endif
                end
                E_OPN: if (ow == 5'(OPN)) est <= E_MRD;
                // a word's read (E_MRD), or a unit's end: the write (E_MWR) or, FAST, a unit read and written at once (E_MRD
                // with unit). One end-of-unit branch for both (fog room: the same assignments; an E_MRD unit that goes on
                // stays in E_MRD, as the fall-through below gives)
                E_MRD, E_MWR: if (m_ack) begin
                    if (est == E_MRD) begin                         // (a word's read, or a unit's)
                        e_src[31:28] <= 4'd0;                       // (always 0; written with the step so that the proof needs no invariant)
                        if (s_go) e_src[27:2] <= sword;
                        if (s_mv && !sz32) e_src[1] <= !e_src[1];
                    end
`ifndef DMA_MRG_MUT
                    if (est == E_MRD && !unit) begin
`else               // mutant (simulation): a FAST unit read taken as a plain read
                    if (est == E_MRD) begin
`endif
                        e_data <= m_rdata; est <= E_MWR;
                        e_fv <= FILL1 && e_sctl == 2'd2 && e_src[27:4] == 24'h40000E;
                    end else begin
                        // FAST (E_MRD): the unit's read and write are both done
                        e_dst[31:28] <= 4'd0;
                        if (d_go) e_dst[27:2] <= dword;
                        if (d_mv && !sz32) e_dst[1] <= !e_dst[1];
                        e_rem <= rem_dec; e_chunk <= chk_dec;
                        if (NXT && (rem_last || gx && chk_last)) run[ek] <= 1'b0;      // before the save, which picks (`busy` holds until then)
                        if (rem_last)            begin e_why <= 2'd2; est <= E_SAVE; end
                        else if (gx && chk_last)  begin e_why <= 2'd1; est <= E_SAVE; end
                        else if (higher)                 begin e_why <= 2'd0; est <= E_SAVE; end
                        else est <= est == E_MWR && FILL1 && e_fv ? E_MWR : E_MRD;
                    end
                end
                E_SAVE: if (save_go) begin
                    case (e_why)
                        2'd0: resume[ek] <= 1'b1;
                        2'd1: run[ek] <= 1'b0;
                        default: begin
                            run[ek] <= 1'b0; inprog[ek] <= 1'b0;
                            if (!e_cnt[25]) en[ek] <= 1'b0;
                            fin_v <= e_cnt[30];
                        end
                    endcase
                    est <= E_IDLE;
                    if (nx_go) begin ek <= npick; e_res <= resume[npick]; e_nx <= 1'b1; est <= E_RSD; end
                end
                default: est <= E_IDLE;
            endcase

            // CPU CNT writes
            if (cnt_we && be[3]) en[k] <= wdata[31];
            if (rise) begin
`ifdef DMA_HBA_MUT
                if (HBA && !cpu) hb_new[ch] <= 1'b0;             // (mutant: the late pulse starts it, as before)
`elsif DMA_HBA_ALL_MUT
                if (HBA && !cpu) hb_new[ch] <= 1'b1;             // (mutant: the first pulse skipped even if its HBlank came after the enable)
`else
                if (HBA && !LQ && !cpu) hb_new[ch] <= hb_wait;
`ifndef DMA_LQB_MUT                                                             // (mutant: and one enabled anew in the vertical blank)
                if (LQ && !cpu && (hb_wait || !wdata[25])) hb_new[ch] <= hb_wait;   // (one without repeat: the late pulse takes it. A handler sets it again on every line)
`endif
`endif
                mode[k] <= cpu ? {1'b0, wdata[29:28]} : wdata[29:27];
`ifdef DMA_RST_MUT
                if (RST) inprog[ek] <= 1'b0;                     // (mutant: the engine's last channel, not the one enabled)
`else
                if (RST) inprog[k] <= 1'b0;
`endif
                if (HBN && !cpu) hbn_w[ch] <= 1'b0;
`ifndef DMA_CTL_MUT
                if (k == ek) {e_sctl, e_dctl} <= wdata[24:21];   // the loaded channel enabled again in its run
`endif
            end
            if (rise && (cpu ? wdata[29:28] == 2'd0 : wdata[29:27] == 3'd0)) run[k] <= 1'b1;
        end
    end

    wire   sv = NXT && est == E_SAVE;                                            // the ended channel counts as running until it is saved
    assign busy = {|run[7:4] || sv && ek[2], |run[3:0] || sv && !ek[2]};
    assign dbg_run = run | {7'd0, sv} << ek;
    always_comb begin
        hb_run = 1'b0;
`ifdef DMA_HBR_MUT
        for (int i = 0; i < 4; i++) if (run[i]) hb_run = 1'b1;                       // (mutant: any ARM9 channel)
`else
        for (int i = 0; i < 4; i++) if (run[i] && mode[i] == 3'd2) hb_run = 1'b1;
        if (sv && !ek[2] && mode[{1'b0, ek[1:0]}] == 3'd2) hb_run = 1'b1;
`endif
    end
    always_comb begin
        m_run = 1'b0;
`ifdef DMA_LQR_MUT
        for (int i = 3; i >= 0; i--) if (run[i] && mode[i] == 3'd2) m_run = hbm_q[i];                    // (mutant: a lower channel that runs isn't seen)
`else
        for (int i = 3; i >= 0; i--) if (run[i]) m_run = LQ && mode[i] == 3'd2 && hbm_q[i];
`endif
        m_pend = 1'b0;
`ifndef DMA_LQP_MUT                                                             // (mutant: a pulse can meet a channel that hasn't done the last one)
        for (int i = 0; i < 4; i++) if (LQ && run[i] && (mode[i] == 3'd2 && hbm_q[i] || hbn_w[i])) m_pend = 1'b1;
`endif
    end
    wire  [7:0] fin_irq = {8{fin_v}} & (8'd1 << fin_k);
`ifdef DMA_FINV_MUT
    assign irq9 = fin_irq[3:0] | {3'd0, fin_v & fin_k[2]};   // (mutant: an ARM7 finish also raises ARM9 DMA 0)
`else
    assign irq9 = fin_irq[3:0];
`endif
    assign irq7 = fin_irq[7:4];
endmodule
