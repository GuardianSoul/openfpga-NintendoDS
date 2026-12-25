    // ---------------- +a9op: ARM9 time per operation, the core's and the DS's (sim only) ----------------
    // Every clk_sys clock (one ARM9 clock) the ARM9 is not halted is charged once: to the data access its M stage waits
    // on (region, load/store, cached/not), to an instruction line or uncached fetch D has run dry on, or to "run".
    // Beside it a DS model prices the same accepted accesses: the DS's caches (tags only: I 8 KiB, D 4 KiB, 4 ways, one
    // round-robin counter each, R94/R95), its 10-entry write buffer (R97/R98) on the model's own clock ds_t, and the
    // measured unit costs below (hwref runs 4/22/35, core-vs-ds Appendix A), in ARM9 clocks (2 x system cycles).
    // Not modelled: bus contention with DMA and the ARM7 (the same on both sides here), main-RAM row effects.
    // Classes: 0 main cached load, 1 main cached store, 2 main uncached load, 3 main uncached store, 4 VRAM load,
    // 5 VRAM store, 6 I/O load, 7 I/O store, 8 GX port store/load, 9 palette/OAM load, 10 palette/OAM store, 11 TCM,
    // 12 other, 13 CP15 maintenance, 14 I-line, 15 uncached fetch
`define A9P dut.ds.u_cpud.g_one.u_cpu
    bit a9op = 0;
    initial a9op = $test$plusargs("a9op");
    longint ao_n [0:15], ao_seq [0:15], ao_core [0:15], ao_ds [0:15];     // accesses, LDM/STM followers, core stall clocks, DS stall clocks
    longint ao_run = 0, ao_halt = 0, ao_ret = 0, ao_dma = 0, ao_b3d = 0, ao_drain = 0, ao_cm = 0, ao_dm = 0, ao_ci = 0, ao_di = 0;
    real    ds_t = 0;                       // the DS model's clock
    real    wbq [$];                        // its write buffer: each entry's drain end
    logic [26:0] dt_d [0:31][0:3]; bit dv_d [0:31][0:3]; int rr_d = 0;
    logic [26:0] dt_i [0:63][0:3]; bit dv_i [0:63][0:3]; int rr_i = 0;
    logic [31:0] ao_lpc = '1, ao_la = 0; logic [26:0] ao_il = '1; bit ao_lwe = 0;
    int ao_f = -1, ao_hc = 12;
    longint ao_cd [0:15];                   // core stall clocks while an ARM9 DMA is busy (a9prof's signal: the gaps between its transfers too)
    initial foreach (ao_cd[i]) ao_cd[i] = 0;
    // LDM/STM and single loads with base write-back issued by D: STM IA/DB, STM IB/DA, LDM IA/DB without write-back,
    // LDM IA/DB with write-back, ... and the PC in the list, LDM IB/DA; LDR/LDRH/LDRB with write-back; Thumb PUSH/POP included
    longint ao_b [0:6];
    initial foreach (ao_b[i]) ao_b[i] = 0;
    initial foreach (ao_n[i]) begin ao_n[i] = 0; ao_seq[i] = 0; ao_core[i] = 0; ao_ds[i] = 0; end
    function automatic int ao_cls(input logic [31:0] a, input bit we, input bit tcm, input bit cach);
        if (tcm) return 11;
        case (a[31:24])
            8'h02: return (cach ? 0 : 2) + 32'(we);
            8'h06: return 4 + 32'(we);
            8'h04: return a[23:12] == 0 && a[11:0] >= 12'h320 && a[11:0] < 12'h6A4 ? 8 : 6 + 32'(we);
            8'h05, 8'h07: return 9 + 32'(we);
            default: return 12;
        endcase
    endfunction
    // the DS's extra clocks of a store going through the write buffer that drains in c clocks
    function automatic real ao_wb(input real c);
        real w; w = 0;
        while (wbq.size() != 0 && wbq[0] <= ds_t) void'(wbq.pop_front());
        if (wbq.size() >= 10) begin w = wbq[0] - ds_t; void'(wbq.pop_front()); end
        wbq.push_back((wbq.size() != 0 && wbq[$] > ds_t + w ? wbq[$] : ds_t + w) + c);
        return w + 1;                       // (issue: 1 system cycle)
    endfunction
    function automatic real ao_wait();      // a read or fill behind the write buffer waits for it (R99)
        real w; w = wbq.size() != 0 && wbq[$] > ds_t ? wbq[$] - ds_t : 0;
        wbq.delete(); return w;
    endfunction
    always @(posedge dut.clk_sys) if (a9op && dut.ds.u_cpud.cpu_rst9 === 1'b0) begin
        automatic int c = -1;
        automatic real d = 0;
        automatic bit hit = 0, seq = 0, tcm = 0;
        automatic logic [31:0] a = `A9P.u_mem9.w_addr;
        automatic bit we = `A9P.u_mem9.w_we;
        tcm = `A9P.u_mem9.wd_itcm || `A9P.u_mem9.wd_dtcm;
        if (`A9P.g_a9c.u_core9.dbg_retire) ao_ret++;
        if (`A9P.g_a9c.u_core9.halted) ao_halt++;
        else if (`A9P.g_a9c.u_core9.stall) begin
            // the access M waits on: a refused one is sent again only every other clock, and between its tries w_addr
            // already holds the next instruction's address, so the class is kept from the last try
            if (`A9P.u_mem9.wq_e || `A9P.u_mem9.wcp_e) ao_hc = `A9P.u_mem9.wcp_e ? 13 : ao_cls(a, we, tcm, `A9P.u_mem9.wd_cach);
            c = ao_hc;
            ao_core[c]++;
            if (dut.ds.diag_c_ev[3]) begin ao_dma++; ao_cd[c]++; end
            else if (dut.ds.u_mrarb.own == 2'd2) ao_b3d++;
            if (`A9P.u_mem9.dp_v && (`A9P.u_mem9.st == `A9P.u_mem9.S_WDRAIN || `A9P.u_mem9.st == `A9P.u_mem9.S_EVDRN)) ao_drain++;
        end else if (!`A9P.g_a9c.u_core9.h_v && (`A9P.u_mem9.ip_v || (`A9P.u_mem9.f_req && !`A9P.u_mem9.i_ok))) begin
            ao_core[`A9P.u_mem9.f_cach ? 14 : 15]++;
            if (dut.ds.diag_c_ev[3]) begin ao_dma++; ao_cd[`A9P.u_mem9.f_cach ? 14 : 15]++; end
            else if (dut.ds.u_mrarb.own == 2'd2) ao_b3d++;
        end else begin ao_run++; ds_t += 1; end
        if (`A9P.g_a9c.u_core9.d_go && `A9P.g_a9c.u_core9.ustep == 2'd0) begin
            automatic logic [31:0] i = `A9P.g_a9c.u_core9.c_ins;
            if (`A9P.g_a9c.u_core9.c_cls == arm_pkg::C_BLK)
                ao_b[i[24] == i[23] ? (i[20] ? 5 : 1) : !i[20] ? 0 : !i[21] ? 2 : i[15] ? 4 : 3]++;
            else if ((`A9P.g_a9c.u_core9.c_cls == arm_pkg::C_SDT || `A9P.g_a9c.u_core9.c_cls == arm_pkg::C_HW) && i[20] && (!i[24] || i[21])) ao_b[6]++;
        end
        if (`A9P.u_mem9.dg_fill[0]) ao_cm++;
        if (`A9P.u_mem9.dg_fill[1]) ao_ci++;
        // an accepted data access
        if (`A9P.u_mem9.wq_e && `A9P.u_mem9.d_ok) begin
            c = ao_cls(a, we, tcm, `A9P.u_mem9.wd_cach);
            seq = `A9P.g_a9c.u_core9.m_pc == ao_lpc && a == ao_la + 4 && we == ao_lwe;
            ao_lpc = `A9P.g_a9c.u_core9.m_pc; ao_la = a; ao_lwe = we;
            ao_n[c]++; if (seq) ao_seq[c]++;
            if (c <= 1) begin               // the DS's D cache
                for (int w = 0; w < 4; w++) if (dv_d[a[9:5]][w] && dt_d[a[9:5]][w] == a[31:5]) hit = 1;
                if (!hit && !we) begin dt_d[a[9:5]][rr_d] = a[31:5]; dv_d[a[9:5]][rr_d] = 1; rr_d = (rr_d + 1) & 3; ao_dm++; end
            end
            case (c)
                0:  d = hit ? 0 : ao_wait() + 45;
                1:  d = hit ? (seq ? 0 : 1) : ao_wb(seq ? 4 : `A9P.u_mem9.w_be == 4'hF ? 18 : 16);
                2:  d = seq ? 4 : ao_wait() + 17;
                3:  d = `A9P.u_mem9.wd_buf ? ao_wb(seq ? 4 : `A9P.u_mem9.w_be == 4'hF ? 18 : 16) : seq ? 3 : ao_wait() + 17;
                4:  d = seq ? 3 : ao_wait() + 9;
                5:  d = seq ? 3 : ao_wait() + (`A9P.u_mem9.w_be == 4'hF ? 9 : 7);
                6, 7, 8: d = seq ? 1 : ao_wait() + 7;
                9, 10: d = seq ? 3 : ao_wait() + (a[25] ? 7 : 10);
                11: d = `A9P.u_mem9.wd_itcm && !seq ? 1 : 0;
                default: d = seq ? 4 : ao_wait() + 17;
            endcase
            ao_ds[c] += longint'(d); ds_t += d;
        end
        // CP15 cache maintenance empties the model's lines too
        if (`A9P.u_mem9.wcp_e && `A9P.u_mem9.cp_isop && `A9P.u_mem9.cp_ok) begin
            automatic logic [31:0] v = `A9P.u_mem9.w_wdata;
            ao_n[13]++; ds_t += 1;
            case (`A9P.u_mem9.cp_kind)
                3'd2: foreach (dv_d[s, w]) dv_d[s][w] = 0;
                3'd3: begin foreach (dv_i[s, w]) dv_i[s][w] = 0; ao_il = '1; end
                3'd4: if (`A9P.u_mem9.w_crm == 4'd5) begin
                          for (int w = 0; w < 4; w++) if (dt_i[v[10:5]][w] == v[31:5]) dv_i[v[10:5]][w] = 0; ao_il = '1;
                      end else if (`A9P.u_mem9.w_crm != 4'd10) begin
                          if (`A9P.u_mem9.w_opc2 == 3'd2) dv_d[v[9:5]][v[31:30]] = 0;
                          else for (int w = 0; w < 4; w++) if (dt_d[v[9:5]][w] == v[31:5]) dv_d[v[9:5]][w] = 0;
                      end
                default: ;
            endcase
        end
        // an accepted fetch: a new line looks the DS's I cache up
        if (`A9P.u_mem9.f_req && `A9P.u_mem9.i_ok) begin
            automatic logic [31:0] f = `A9P.u_mem9.f_addr;
            if (`A9P.u_mem9.f_cach) begin
                if (f[31:5] != ao_il) begin
                    ao_il = f[31:5]; ao_n[14]++; hit = 0;
                    for (int w = 0; w < 4; w++) if (dv_i[f[10:5]][w] && dt_i[f[10:5]][w] == f[31:5]) hit = 1;
                    if (!hit) begin
                        dt_i[f[10:5]][rr_i] = f[31:5]; dv_i[f[10:5]][rr_i] = 1; rr_i = (rr_i + 1) & 3; ao_di++;
                        d = ao_wait() + 45; ao_ds[14] += longint'(d); ds_t += d;
                    end
                end
            end else if (!(`A9P.u_mem9.itcm_en && `A9P.u_mem9.f_tm)) begin
                ao_n[15]++; ao_ds[15] += 17; ds_t += 17;
            end
        end
        if (v_frames != ao_f) begin
            if (ao_f >= 0) begin
                $display("a9op frame %0d run %0d halt %0d retired %0d | under dma %0d behind3d %0d in_drain %0d | D fills core %0d ds %0d I fills core %0d ds %0d",
                         ao_f, ao_run, ao_halt, ao_ret, ao_dma, ao_b3d, ao_drain, ao_cm, ao_dm, ao_ci, ao_di);
                $write("a9opc frame %0d", ao_f);
                for (int i = 0; i < 16; i++) $write(" %0d:%0d/%0d/%0d/%0d/%0d", i, ao_n[i], ao_seq[i], ao_core[i], ao_ds[i], ao_cd[i]);
                $write("\n");
                $display("a9opb frame %0d stm %0d stm_ibda %0d ldm_nowb %0d ldm_wb %0d ldm_wb_pc %0d ldm_ibda %0d ldr_wb %0d", ao_f, ao_b[0], ao_b[1], ao_b[2], ao_b[3], ao_b[4], ao_b[5], ao_b[6]);
                foreach (ao_b[i]) ao_b[i] = 0;
            end
            ao_f = v_frames;
            foreach (ao_n[i]) begin ao_n[i] = 0; ao_seq[i] = 0; ao_core[i] = 0; ao_ds[i] = 0; ao_cd[i] = 0; end
            ao_run = 0; ao_halt = 0; ao_ret = 0; ao_dma = 0; ao_b3d = 0; ao_drain = 0; ao_cm = 0; ao_dm = 0; ao_ci = 0; ao_di = 0;
        end
    end
`undef A9P
