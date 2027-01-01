#!/usr/bin/env python3
"""nds_top's boot loader and its WiFi block, cut out of two versions of the source, as modules ld_new and ld_old.

    sim/ds/lds/mk.py NEW/nds_top.sv OLD/nds_top.sv > ld.sv"""
import re, sys
def cut(t, a, b):
    assert t.count(a) == 1, a
    i = t.index(a); return t[i:t.index(b, i)]
print("// verilator lint_off MULTITOP")
for k, f in (('new', sys.argv[1]), ('old', sys.argv[2])):
    t = open(f).read()
    ld = cut(t, "    logic        ld_busy, ld_done, ld_sel, ld_bt, ld_ss;", "    assign running = ld_fin;\n") + "    assign running = ld_fin;\n"
    wif = cut(t, "    end else if (WIFI == 3) begin : g_wifi_store\n", "    end else begin : g_wifi_none")
    wif = wif[wif.index('\n') + 1:]
    la = re.search(r"\.l_req\(lw_v\), \.l_addr\((.*?)\), \.l_wdata\((\w+)\), \.l_done\(lw_done\)", t)
    ck = cut(t, "`ifndef ALTERA_RESERVED_QIS\n    generate if (LDS) begin : g_ldck", "endmodule") if 'g_ldck' in t else ''
    print(f"""module ld_{k} (input logic clk, rst, go, sr_ack, l_done, wf_req, io_we, wf_on, wm_ack, input logic [3:0] io_be, input logic [23:2] io_addr,
    input logic [31:0] io_wdata, vs_rdata, sr_rdata, output logic sr_req, sr_we, running, l_req, output logic [1:0] sr_sel, output logic [17:0] sr_addr,
    output logic [15:0] l_addr, output logic [31:0] l_wdata, output logic wf_ack, wf_irq, wm_req, wm_we, output logic [31:0] wf_rdata, wm_wdata,
    output logic [3:0] wm_be, output logic [20:2] wm_addr);
    localparam integer GL_CUT2 = {'4' if k == 'new' else '0'}, WIFI = 3, BOOT_SRAM = 1, WIFI_PORT = 1; localparam bit RDZ = 1;
    logic [1:0] wf_vr; logic g_rvalid;
{'' if 'g_rdata' in ld else '    logic [63:0] g_rdata;'}
{ld}
    assign fw_req = 1'b0, fw_addr = '0, fw_we = 1'b0, lw_done = l_done, l_req = lw_v, l_addr = 16'({la.group(1)}), l_wdata = {la.group(2)};
{wif}
    nds_vram #(@VP@) u_vram (.clk, .rst, .vramcnt('0), .c_req(1'b0), .g_req(1'b0), .cap_we(1'b0), .sv_req(1'b0), .vm_ack(1'b0), .vm_rvalid(1'b0), .vm_rdata(sr_rdata),
        .g_rdata, .g_rvalid{', .ld_we(LDS && ld_busy && sr_ack), .ld_d(sr_rdata)' if 'LDS' in ld else ''});
{ck}endmodule""".replace('@VP@', re.search(r"    nds_vram #\((.*?)\) u_vram", t, re.S).group(1) if False else ''))
