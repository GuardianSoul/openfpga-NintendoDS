// SPDX-License-Identifier: MIT
// Pin model of one Pocket CellularRAM chip (AS1C8M16PL: two 4M x 16 dies on
// CE0#/CE1#) for the Phase 1 test, written from the controller's side of the
// datasheet. Simulation only.
//   - Address: {A[21:16], DQ} is latched while ADV# is low (CE# low).
//   - Asynchronous write (chip clock low): WE# low with the address phase,
//     then data on DQ; the word is stored when WE# or CE# rises, with the
//     byte lanes UB#/LB# seen low during the cycle.
//   Address, data and lanes are sampled on the falling edges of sclk (the
//   controller's clock), so the model needs no X or Z (Verilator is 2-state):
//   the value stored is the last one sampled before the write ends. A rising chip-clock edge
//     during an asynchronous write is an error (on the Pocket the chips then
//     start a burst write: openfpga-PlayStation overnight-decisions.md 2026-10-15).
//   - CRE high: the latched address is a configuration register write;
//     A[19:18] = 2'b10 is the BCR (bit 15 = 0: synchronous mode).
//   - Synchronous burst read (BCR bit 15 = 0): a chip-clock rising edge with
//     CE# and ADV# low and WE# high latches the address. WAIT (driven high
//     whenever CE# is low and no data is out) drops when data is out: the
//     word for edge n >= LAT (n counted from the latching edge) goes out
//     T_CK ns after that edge. Crossing a 128-halfword row adds ROW_WAIT
//     edges of WAIT. DQ is driven only while OE# is low.
//   - Synchronous burst write (BCR bit 15 = 0; docs/store-write-path.md): a chip-clock rising edge with CE#, ADV#
//     and WE# low latches the address; the words go in on edges n = WL, WL+1, ... (WL: the BCR latency code,
//     AS1C8M16PL Table 6 p.27 / Figure 33 p.44 "WAIT asserts for LC cycles", + W_ADJ), with UB#/LB#, until CE#
//     rises. Checked (AS1C8M16PL-70BIN Rev 1.0, Table 16 p.33, p.10): CE# low at most tCEM (4 us); CE# high
//     between accesses at least 15 ns (a refresh opportunity without a clock, Table 16 note 2); with the BCR's
//     8-word wrap (CWF) a write burst stays inside its 8 words; a burst is whole 16-byte records (4 or 8 words:
//     a clock edge after the last word with CE# still low writes one more, p.10 "CE# must go HIGH before any clock
//     edge following the last word"); CE# low at the latching edge at least tCSP (3 ns) before it.
// Storage is sparse; unwritten halfwords read as a function of the address.
// Faults for the sync-burst probe's tests (sim/pocket/psb, docs/results/psram-sbprobe-20261201), off unless asked
// (plusargs named after NAME, e.g. +n1_stuck=40):
//   +<NAME>_stuck=N   read bursts N, N+1, ... (counted from 1) keep WAIT high and send no data, until +<NAME>_stuckn
//                     of them (default 1) have done so (a chip that stops answering: the controller's timeout)
//   +<NAME>_flip=N    the N-th halfword a burst write stores (counted from 1) gets bit +<NAME>_flipbit (default 5)
//                     flipped (a write that lands wrong: the probe's data check)
//   +cram_rec_soft    a burst write that is not whole records or wraps counts in soft_errors (not printed), not errors
//                     (the probe's burst-write latency scan breaks them on purpose; the Pocket model's run keeps going)
`timescale 1ns/1ps
`default_nettype none
module cram_model #(parameter integer LAT = 4, parameter integer ROW_WAIT = 2,
                    parameter real T_CK = 5.0, parameter NAME = "cram", parameter integer W_ADJ = 0) (
    input wire sclk,
    input wire clk,
    input wire [21:16] a,
    inout wire [15:0] dq,
    output wire wait_o,
    input wire adv_n, cre, ce0_n, ce1_n, oe_n, we_n, ub_n, lb_n
);
    reg [15:0] mem [int];
    reg [15:0] bcr [0:1];
    initial begin bcr[0] = 16'h9D1F; bcr[1] = 16'h9D1F; end
    integer errors = 0, writes = 0, bursts = 0, configs = 0, wbursts = 0;
    integer f_stuck = 0, f_stuckn = 1, f_flip = 0, f_flipbit = 5, f_wwords = 0, soft_errors = 0;
    bit rec_soft = 0;
    initial rec_soft = $test$plusargs("cram_rec_soft");
    integer r_wait = 0;                      // +cram_rwait=N: a read burst's first word 0 to N clocks later (WAIT held), another number each burst
    initial void'($value$plusargs("cram_rwait=%d", r_wait));
    reg stuck_b = 0;
    initial begin
        void'($value$plusargs({NAME, "_stuck=%d"}, f_stuck)); void'($value$plusargs({NAME, "_stuckn=%d"}, f_stuckn));
        void'($value$plusargs({NAME, "_flip=%d"}, f_flip)); void'($value$plusargs({NAME, "_flipbit=%d"}, f_flipbit));
    end
    function [15:0] fill(input int i);
        fill = i[15:0] ^ (i[22:7] * 16'h3b) ^ 16'h5a5a;
    endfunction
    function [15:0] peek(input int i);
        peek = mem.exists(i) ? mem[i] : fill(i);
    endfunction

    wire ce = !ce0_n || !ce1_n;
    wire die_now = !ce1_n;
    reg [21:0] addr = 0;
    reg die = 0;
    always @(negedge sclk) if (ce && !adv_n) begin addr <= {a, dq}; die <= die_now; end

    // ---------------- asynchronous writes and configuration ----------------
    wire wr_active = ce && !we_n;
    reg [15:0] wdata = 0;
    reg [1:0] wbe = 0;
    reg wcre = 0;
    always @(negedge sclk)
        if (wr_active) begin
            if (adv_n) wdata <= dq;
            if (!ub_n) wbe[1] <= 1;
            if (!lb_n) wbe[0] <= 1;
            if (cre) wcre <= 1;
        end else begin wbe <= 0; wcre <= cre; end
    // synchronous burst writes (below): the async commit is skipped for them
    reg wbursting = 0, wb_seen = 0;
    always @(negedge wr_active) begin
        if (wb_seen) ;
        else if (wcre) begin
            configs++;
            if (addr[19:18] == 2'b10) bcr[die] = addr[15:0];
        end else begin
            int i;
            reg [15:0] h;
            i = {die, addr};
            h = peek(i);
            if (wbe[0]) h[7:0] = wdata[7:0];
            if (wbe[1]) h[15:8] = wdata[15:8];
            mem[i] = h;
            writes++;
        end
    end

    // ---------------- synchronous burst reads ----------------
    reg bursting = 0;
    integer n = 0, k = 0, stall = 0;
    reg [21:0] baddr = 0;
    reg bdie = 0;
    reg [15:0] dout = 0;
    reg dout_v = 0, wait_r = 1;
    // the write latency for the BCR's latency code (Table 6)
    function integer wl_of(input [15:0] b);
        case (b[13:11]) 3'b010: wl_of = 2; 3'b011: wl_of = 3; 3'b100: wl_of = 4; 3'b101: wl_of = 5;
                        3'b110: wl_of = 6; default: wl_of = 8; endcase
    endfunction
    integer wn = 0, wk = 0, wwl = 0;
    reg [21:0] wbaddr = 0;
    reg wbdie = 0;
    wire wstart = ce && !adv_n && !we_n && !cre && !bcr[die_now][15];
    always @(posedge clk) begin
        if (!ce) begin wbursting = 0; end
        else if (wstart) begin
            wbursting = 1; wb_seen = 1; wbaddr = {a, dq}; wbdie = die_now; wn = 0; wk = 0; wbursts++;
            wwl = wl_of(bcr[die_now]) + W_ADJ;
        end else if (wbursting) begin
            wn++;
            if (wn >= wwl) begin
                int i;
                reg [15:0] h;
                if (!bcr[wbdie][3] && bcr[wbdie][2:0] == 3'b010) begin
                    i = {wbdie, wbaddr[21:3], 3'(wbaddr[2:0] + wk[2:0])};
                    if (wbaddr[2:0] + wk >= 8) begin
                        if (rec_soft) soft_errors++; else errors++;
                        if (errors < 10 && !rec_soft) $display("ERROR %0s: burst write wraps its 8 words (start %h, word %0d) at %0t", NAME, wbaddr, wk, $time);
                    end
                end else i = {wbdie, wbaddr + wk[21:0]};
                h = peek(i);
                if (!lb_n) h[7:0] = dq[7:0];
                if (!ub_n) h[15:8] = dq[15:8];
                f_wwords++;
                if (f_flip != 0 && f_wwords == f_flip) begin
                    h[f_flipbit] = !h[f_flipbit];
                    $display("FAULT %0s: burst-write halfword %0d at %h stored with bit %0d flipped (%h) at %0t", NAME, f_wwords, i, f_flipbit, h, $time);
                end
                mem[i] = h;
                wk++; writes++;
            end
        end
    end
    // CE# timing: low at most tCEM, high at least 15 ns, set up tCSP before a latching edge; a write burst is whole records
    realtime ce_fall = 0, ce_rise = -1000;
    reg ce_q = 0;
    always @(ce0_n or ce1_n) if (ce != ce_q) begin
        ce_q = ce;
        if (ce) begin
            if ($realtime - ce_rise < 15.0 && ce_rise >= 0) begin
                errors++;
                if (errors < 10) $display("ERROR %0s: CE# high %.1f ns between accesses (15 ns) at %0t", NAME, $realtime - ce_rise, $time);
            end
            ce_fall = $realtime;
        end else begin
            ce_rise = $realtime;
            if ($realtime - ce_fall > 4000.0) begin
                errors++;
                if (errors < 10) $display("ERROR %0s: CE# low %.1f ns (tCEM 4 us) at %0t", NAME, $realtime - ce_fall, $time);
            end
            if (wb_seen && wk != 4 && wk != 8) begin
                if (rec_soft) soft_errors++; else errors++;
                if (errors < 10 && !rec_soft) $display("ERROR %0s: burst write of %0d words at %h (whole records: 4 or 8) at %0t", NAME, wk, wbaddr, $time);
            end
            wb_seen = 0;
        end
    end
    always @(posedge clk) if (wstart && $realtime - ce_fall < 3.0) begin
        errors++;
        if (errors < 10) $display("ERROR %0s: CE# low %.1f ns before the latching edge (tCSP 3 ns) at %0t", NAME, $realtime - ce_fall, $time);
    end

    always @(posedge clk) begin
        if (wr_active && !wcre && !wstart && !wbursting) begin
            errors++;
            if (errors < 10) $display("ERROR %0s: chip clock edge during an asynchronous write at %0t", NAME, $time);
        end
        if (!ce) bursting = 0;
        else if (!adv_n && we_n && !bcr[die_now][15]) begin
            bursting = 1; baddr = {a, dq}; bdie = die_now; n = 0; k = 0; bursts++;
            stall = r_wait == 0 ? 0 : (bursts * 7 + bursts / 3) % (r_wait + 1);
            stuck_b = f_stuck != 0 && bursts >= f_stuck && bursts < f_stuck + f_stuckn;
            if (stuck_b) $display("FAULT %0s: read burst %0d at %h: WAIT held, no data at %0t", NAME, bursts, {a, dq}, $time);
            dout_v <= #(T_CK) 0; wait_r <= #(T_CK) 1;
        end else if (bursting) begin
            n++;
            if (n >= (LAT == 4 ? wl_of(bcr[bdie]) : LAT)) begin   // (the BCR's latency code; LAT 4: 641F's code)
                if (stuck_b) begin
                    dout_v <= #(T_CK) 0; wait_r <= #(T_CK) 1;
                end else if (stall > 0) begin
                    stall--;
                    dout_v <= #(T_CK) 0; wait_r <= #(T_CK) 1;
                end else begin
                    // BCR bit 3 = 0 with length 8 (bits 2:0 = 010): the burst wraps within its 8-word block
                    // (nds_psram CWF); otherwise continuous, with the row-boundary wait
                    if (!bcr[bdie][3] && bcr[bdie][2:0] == 3'b010)
                        dout <= #(T_CK) peek({bdie, baddr[21:3], 3'(baddr[2:0] + k[2:0])});
                    else
                        dout <= #(T_CK) peek({bdie, baddr + k[21:0]});
                    dout_v <= #(T_CK) 1; wait_r <= #(T_CK) 0;
                    k++;
                    if ((bcr[bdie][3] || bcr[bdie][2:0] != 3'b010) && ((baddr + k) & 22'h7F) == 0) stall = ROW_WAIT;
                end
            end
        end
    end
    assign dq = (ce && !oe_n && we_n && bursting && dout_v) ? dout : 16'bz;
    assign wait_o = ce ? (bursting ? wait_r : 1'b1) : 1'bz;
endmodule
`default_nettype wire
