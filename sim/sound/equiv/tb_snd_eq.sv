// Sound engine equivalence: rtl/sound against an earlier revision (old_sound,
// renamed by snd_eq.sh), side by side on random ARM7 register traffic, ticks
// and memory latency, every output compared every cycle. Both engines see
// the same acks and read data, driven from the new one's requests, so the
// first difference in a request is reported where it happens.
module tb_snd_eq;
    logic clk = 0, rst = 1, ce = 1, tick = 0;
    logic        reg_req = 0, reg_we = 0;
    logic [1:0]  reg_size = 2;
    logic [8:0]  reg_addr = 0;
    logic [31:0] reg_wdata = 0;
    logic        mem_ack = 0, mem_rvalid = 0;
    logic [31:0] mem_rdata = 0;
    logic        n_reg_ack, o_reg_ack, n_mem_req, o_mem_req, n_mem_we, o_mem_we;
    logic [31:0] n_reg_rdata, o_reg_rdata, n_mem_wdata, o_mem_wdata;
    logic [24:0] n_mem_addr, o_mem_addr;
    logic        n_out_valid, o_out_valid, n_out_pre, o_out_pre, n_overrun, o_overrun, n_late, o_late;
    logic [15:0] n_out_l, o_out_l, n_out_r, o_out_r;
    logic [9:0]  n_dac_l, o_dac_l, n_dac_r, o_dac_r;
`ifdef SND_EQ_NOCAP
    localparam bit CAP = 1'b0;   // SND_DEFS=SND_EQ_NOCAP: both engines without the capture units (SND_CAPTURE 0 builds)
`else
    localparam bit CAP = 1'b1;
`endif
`ifdef SND_EQ_CAPDS
    localparam bit CDS = 1'b1;   // SND_DEFS=SND_EQ_CAPDS: both engines with the DS's capture (the Pocket build's SND_CAP_DS 1)
`else
    localparam bit CDS = 1'b0;
`endif
`ifdef SND_EQ_PANW0
    localparam bit PW0 = 1'b1;   // SND_DEFS=SND_EQ_PANW0: the new engine alone with PAN_W0
`else
    localparam bit PW0 = 1'b0;
`endif
`ifdef SND_EQ_RUN1
    localparam bit R1 = 1'b1;    // SND_DEFS=SND_EQ_RUN1: the new engine alone with RUN1 (the run state in one M10K)
`else
    localparam bit R1 = 1'b0;
`endif
`ifdef SND_EQ_CARD               // SND_DEFS=SND_EQ_CARD: both engines as the Pocket build has them (core_top_ds SND_*, GL_CUT 8, NO_MIR 8)
    sound #(.NM(1'b1), .TM(63), .BUSY_RAM(1'b1), .CAPTURE(1'b1), .CAP_DS(1'b1), .HOLD_DS(2), .SHORT_DS(1'b1), .LAST_DS(1'b1), .PAN_W0(1'b1), .RUN1(R1)) u_new (
`else
    sound #(.CAPTURE(CAP), .CAP_DS(CDS), .PAN_W0(PW0), .RUN1(R1)) u_new (
`endif
        .clk, .ce, .rst, .tick, .power(1'b1), .reg_req, .reg_we, .reg_size, .reg_addr, .reg_wdata,
        .reg_ack(n_reg_ack), .reg_rdata(n_reg_rdata), .mem_req(n_mem_req), .mem_we(n_mem_we), .mem_addr(n_mem_addr),
        .mem_wdata(n_mem_wdata), .mem_ack, .mem_rvalid, .mem_rdata, .out_valid(n_out_valid), .out_pre(n_out_pre), .out_l(n_out_l),
        .out_r(n_out_r), .dac_l(n_dac_l), .dac_r(n_dac_r), .overrun(n_overrun), .late(n_late));
`ifdef SND_EQ_CARD
    old_sound #(.NM(1'b1), .TM(63), .BUSY_RAM(1'b1), .CAPTURE(1'b1), .CAP_DS(1'b1), .HOLD_DS(2), .SHORT_DS(1'b1), .LAST_DS(1'b1), .PAN_W0(1'b1)) u_old (
`else
    old_sound #(.CAPTURE(CAP), .CAP_DS(CDS)) u_old (
`endif
        .clk, .ce, .rst, .tick, .power(1'b1), .reg_req, .reg_we, .reg_size, .reg_addr, .reg_wdata,
        .reg_ack(o_reg_ack), .reg_rdata(o_reg_rdata), .mem_req(o_mem_req), .mem_we(o_mem_we), .mem_addr(o_mem_addr),
        .mem_wdata(o_mem_wdata), .mem_ack, .mem_rvalid, .mem_rdata, .out_valid(o_out_valid), .out_pre(o_out_pre), .out_l(o_out_l),
        .out_r(o_out_r), .dac_l(o_dac_l), .dac_r(o_dac_r), .overrun(o_overrun), .late(o_late));

    int unsigned seed = 1, cycles = 2000000, half = 0;
    longint bad = 0, nint = 0, n_itc = 0, n_out = 0, n_rd = 0;
    logic [24:0] rq [$];
    always #1 clk = ~clk;

    function automatic logic [31:0] h32(input logic [31:0] x);
        x = x ^ (x >> 16); x = x * 32'h7feb352d; x = x ^ (x >> 15); x = x * 32'h846ca68b; return x ^ (x >> 16);
    endfunction
    function automatic logic [31:0] rnd_reg(input logic [8:0] a);
        logic [31:0] v = $urandom;
        case (a[3:2])
            2'd0: begin                     // SOUNDxCNT: formats 0-3, repeat modes, start often
                v[31] = ($urandom % 3) != 0; v[28:27] = $urandom % 4; v[30:29] = ($urandom % 2) ? 2'd2 : $urandom % 4;
            end
            2'd1: begin
                v = {7'd0, 6'($urandom), 17'($urandom), 2'd0};   // SAD in a small window
`ifdef SND_EQ_CARD
                v[25] = ($urandom % 8) != 0;                     // (in main RAM: below it NM plays silence)
`endif
            end
            2'd2: v = {$urandom % 16'd24, 16'hF000 | 16'($urandom)};   // PNT small, fast timer
            default: v = ($urandom % 8 == 0) ? 32'd0 : ($urandom % 8 == 0) ? $urandom % (1 << 21) : $urandom % 512;   // LEN: sometimes 0 or full width
        endcase
        if (a == 9'h114 || a == 9'h11C) v = ($urandom % 4 == 0) ? 32'd0 : $urandom % 64;   // capture LEN: 0 is one word
        return v;
    endfunction

    initial begin
        void'($value$plusargs("seed=%d", seed));
        void'($value$plusargs("cycles=%d", cycles));
        void'($value$plusargs("half=%d", half));
        void'($urandom(seed));
        repeat (4) @(negedge clk);
        rst = 0;
    end

    int unsigned cyc = 0, tcnt = 0, gap = 0;
    logic w_all, w_mix;
    logic [36:0] w_nib;
    always @(negedge clk) begin
        cyc++;
        // outputs, compared before every edge
        if (!rst && (n_reg_ack !== o_reg_ack || (n_reg_ack && n_reg_rdata !== o_reg_rdata) ||
            n_mem_req !== o_mem_req || (n_mem_req && (n_mem_we !== o_mem_we || n_mem_addr !== o_mem_addr ||
            (n_mem_we && n_mem_wdata !== o_mem_wdata))) || n_out_valid !== o_out_valid || n_out_pre !== o_out_pre || n_out_l !== o_out_l ||
            n_out_r !== o_out_r || n_dac_l !== o_dac_l || n_dac_r !== o_dac_r || n_overrun !== o_overrun || n_late !== o_late)) begin
            bad++;
            if (bad <= 5) $display("cycle %0d: new ack %b rd %h req %b we %b a %h out %b %h %h | old ack %b rd %h req %b we %b a %h out %b %h %h",
                cyc, n_reg_ack, n_reg_rdata, n_mem_req, n_mem_we, n_mem_addr, n_out_valid, n_out_l, n_out_r,
                o_reg_ack, o_reg_rdata, o_mem_req, o_mem_we, o_mem_addr, o_out_valid, o_out_l, o_out_r);
        end
        // the engine state too (the outputs alone hide a sample's low bits behind the mixer's >> 10 and the
        // master volume's >> 15): state, entry, the working set's live fields and the mixer, every cycle
        // (RUN1: the words from the load's end to the store's first clock, w7 and the sample in S_MIX too; elsewhere they are on their way. w6[31:29],
        // which only RUN1 loads, in S_ITC, their one reader)
        w_all = !R1 || (u_old.st inside {u_old.S_CH, u_old.S_RETAG, u_old.S_FILL, u_old.S_ITA, u_old.S_ITB, u_old.S_ITC, u_old.S_CAP, u_old.S_CAPA, u_old.S_CFL, u_old.S_STORE});
        w_mix = w_all || u_old.st == u_old.S_MIX;
        w_nib = !R1 || u_old.st == u_old.S_ITC ? '0 : 37'(3'd7) << 29;
        if (!rst && (u_new.st !== u_old.st || u_new.ent !== u_old.ent || (w_mix && u_new.w4[31:16] !== u_old.w4[31:16]) || (w_all && (u_new.w4[15:0] !== u_old.w4[15:0] ||
            u_new.w5[38:0] !== u_old.w5[38:0] || ((u_new.w6[36:0] ^ u_old.w6[36:0]) & ~w_nib) !== '0)) || (w_mix && u_new.w7[23:0] !== u_old.w7[23:0]) ||
            u_new.accl !== u_old.accl || u_new.accr !== u_old.accr)) begin
            bad++; nint++;
            if (nint <= 3) $display("cycle %0d: engine state differs: st %0d/%0d ent %0d/%0d w4 %h/%h w5 %h/%h w6 %h/%h w7 %h/%h",
                cyc, u_new.st, u_old.st, u_new.ent, u_old.ent, u_new.w4[31:0], u_old.w4[31:0], u_new.w5[38:0], u_old.w5[38:0],
                u_new.w6[36:0], u_old.w6[36:0], u_new.w7[23:0], u_old.w7[23:0]);
        end
        if (u_new.st == u_new.S_ITC && ce) n_itc++;
        if (n_out_valid && ce) n_out++;
        if (cyc >= cycles) begin
            if (bad) $write("DIFFER"); else $write("EQUIVALENT");
            $display(": %0d cycles, %0d differing (%0d in the engine state; seed %0d, half %0d): %0d output steps, %0d ADPCM decodes, %0d memory reads",
                cycles, bad, nint, seed, half, n_out, n_itc, n_rd);
            $finish;
        end
        // half: the engine's ce every other clk; the stimulus changes only on ce edges
        if (half) ce = !ce;
        if (!half || ce) begin
            // memory: an ack per request edge at random, reads answer in order 0-12 edges later
            mem_ack = n_mem_req && ($urandom % 4 != 0);   // taken at the next edge
            if (mem_ack && !n_mem_we) begin rq.push_back(n_mem_addr); n_rd++; end
            mem_rvalid = 0;
            if (rq.size() != 0 && ($urandom % 3 == 0)) begin mem_rvalid = 1; mem_rdata = h32({7'd0, rq.pop_front()} ^ seed); end
            // ticks: one per 1,024 engine clocks
            tick = 0;
            if (++tcnt == 1024) begin tcnt = 0; tick = 1; end
            // registers: one access at a time, held until acked
            if (reg_req && n_reg_ack) begin reg_req = 0; gap = $urandom % 600; end
            else if (!reg_req && !rst) begin
                if (gap != 0) gap--;
                else begin
                    reg_req = 1; reg_we = ($urandom % 5) != 0;
                    if ($urandom % 12 == 0) reg_addr = 9'h100 + 9'(($urandom % 8) * 4);   // SOUNDCNT, bias, capture
                    else reg_addr = {1'b0, 4'($urandom), 2'($urandom), 2'b00};
                    reg_size = 2; reg_wdata = (reg_addr[8] && reg_addr != 9'h114 && reg_addr != 9'h11C) ? $urandom : rnd_reg(reg_addr);
                    if (reg_addr == 9'h100) reg_wdata[15] = 1'b1;         // master enable
                    if ($urandom % 6 == 0) begin                         // 8/16-bit writes
                        reg_size = $urandom % 2; reg_addr[1:0] = reg_size ? {$urandom % 2, 1'b0} : 2'($urandom);
                    end
                end
            end
        end
    end
    longint c_cfl=0,c_wr=0,c_sel=0,c_noise=0,c_psg=0,c_stop=0,c_loop=0,c_lsv=0,c_late=0,c_moff=0,c_ovf=0,c_capend=0,c_burst0=0,c_qfull=0,c_r8=0,c_r16=0;
    always @(posedge clk) if (!rst && ce) begin
        if (u_new.cfl_go) c_cfl++; if (n_mem_req && n_mem_we && mem_ack) c_wr++; if (u_new.sel_go) c_sel++;
        if (u_new.ita_go && u_new.f_fmt==3 && u_new.noise_ch) c_noise++; if (u_new.ita_go && u_new.f_fmt==3 && !u_new.noise_ch) c_psg++;
        if (u_new.st==u_new.S_ITA && u_new.f_t17 && u_new.it_stop) c_stop++; if (u_new.itb_go && u_new.act==u_new.A_LOOP) c_loop++;
        if (u_new.lsv_itc && u_new.at_loop) c_lsv++; if (n_late) c_late++; if (u_new.st==u_new.S_IDLE && u_new.tick_pend && !u_new.soundcnt[15]) c_moff++;
        if (u_new.st==u_new.S_OUT && u_new.m_ovf) c_ovf++; if (u_new.cap_end) c_capend++; if (u_new.fill_go && u_new.burst==0) c_burst0++;
        if (u_new.st==u_new.S_FILL && !u_new.fill_go) c_qfull++; if (u_new.st==u_new.S_REG && u_new.reg_size==0) c_r8++; if (u_new.st==u_new.S_REG && u_new.reg_size==1) c_r16++;
    end
    final $display("cov cfl %0d capwr %0d selpass %0d noise %0d psg %0d stop %0d adpcmloop %0d loopsave %0d late %0d masteroff %0d outclamp %0d capend %0d burst0 %0d qfullwait %0d reg8 %0d reg16 %0d",
        c_cfl,c_wr,c_sel,c_noise,c_psg,c_stop,c_loop,c_lsv,c_late,c_moff,c_ovf,c_capend,c_burst0,c_qfull,c_r8,c_r16);
endmodule
