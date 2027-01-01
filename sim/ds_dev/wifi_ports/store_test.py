#!/usr/bin/env python3
"""nds_top's WIFI 3 block (g_wifi_store) alone, cut out of the source: what a game's WiFi start reads back.

    sim/ds_dev/wifi_ports/store_test.py [NDS_TOP.SV]

1. HeartGold's recorded WiFi start (sim/ds/wifi_hg.txt): every read equals the block's without the RAM's data ports.
2. The register self-test of HeartGold's ARM7 program (its list of registers and masks): 0xFFFF and 0x5A5A read back.
3. The data ports: 0x070 writes and 0x060 reads the RAM, stepping.
Planted bugs must each fail; the first is the port as it was in 067u, 078 (HG/SS: "A communication error has occurred").
"""
import re, shutil, subprocess, sys, tempfile
from pathlib import Path
ROOT = Path(__file__).resolve().parents[3]
V = shutil.which('verilator') or str(Path.cwd() / 'build/tools/oss-cad-suite/bin/verilator')
REGS = [(0x006, 0x3F), (0x018, 0xFFFF), (0x01A, 0xFFFF), (0x01C, 0xFFFF), (0x020, 0xFFFF), (0x022, 0xFFFF), (0x024, 0xFFFF), (0x02A, 0x7FF),
        (0x050, 0xFFFF), (0x052, 0xFFFF), (0x056, 0xFFE), (0x058, 0x1FFE), (0x05A, 0xFFE), (0x05C, 0xFFF), (0x062, 0x1FFE), (0x064, 0xFFF),
        (0x068, 0x1FFE), (0x06C, 0xFFF), (0x074, 0x1FFE), (0x122, 0xFFFF), (0x124, 0xFFFF), (0x128, 0xFFFF), (0x130, 0xFFF), (0x132, 0x8FFF),
        (0x134, 0xFFFF), (0x140, 0xFFFF), (0x142, 0xFFFF)]
MUT = [("the port takes the whole word (067u)", "!wl_ram && io_be[0] && (io_we ?", "!wl_ram && (io_we ?"),
       ("the port never answers", "WIFI_PORT != 0 && !wl_ram && io_be[0]", "1'b0 && !wl_ram && io_be[0]"),
       ("the address stands still", "wl_pa <= wl_pa + 12'd1;", "wl_pa <= wl_pa;")]
TB = r'''
module blk #(parameter integer WIFI_PORT = 1) (input logic clk, rst, wf_req, io_we, input logic [3:0] io_be, input logic [31:0] io_addr, io_wdata,
    output logic wf_ack, output logic [31:0] wf_rdata);
    logic wf_irq, wm_req, wm_we, wm_ack; logic [20:2] wm_addr; logic [3:0] wm_be; logic [31:0] wm_wdata, vs_rdata;
    logic [31:0] mem [0:16383]; initial for (int i = 0; i < 16384; i++) mem[i] = 32'hDEAD0000 + i;
    logic [2:0] d = 0;
    always_ff @(posedge clk) begin                    // nds_vram's save port: an answer some clocks later
        wm_ack <= 0; d <= wm_req && !wm_ack ? d + 1 : 0;
        if (d == 5) begin wm_ack <= 1; d <= 0; vs_rdata <= mem[wm_addr[15:2]];
            if (wm_we) for (int b = 0; b < 4; b++) if (wm_be[b]) mem[wm_addr[15:2]][8*b +: 8] <= wm_wdata[8*b +: 8]; end
    end
@@
endmodule
module tb; logic clk = 0; always #5 clk = !clk;
    logic rst = 1, req = 0, we = 0; logic [3:0] be = 0; logic [31:0] a = 0, w = 0; logic ka, kb; logic [31:0] ra, rb;
    blk #(1) u1 (.clk, .rst, .wf_req(req), .io_we(we), .io_be(be), .io_addr(a), .io_wdata(w), .wf_ack(ka), .wf_rdata(ra));
    blk #(0) u0 (.clk, .rst, .wf_req(req), .io_we(we), .io_be(be), .io_addr(a), .io_wdata(w), .wf_ack(kb), .wf_rdata(rb));
    int f, n, bad = 0, reads = 0; string op; int unsigned x, m, d;
    task acc(input bit iw, input [31:0] ad, input [3:0] e, input [31:0] da);
        @(negedge clk); we = iw; a = ad; be = e; w = da; req = 1; @(negedge clk); req = 0; while (!ka) @(negedge clk);
        if (ka !== kb) begin bad++; $display("ack differs %x", ad); end
    endtask
    initial begin
        repeat (4) @(negedge clk); rst = 0;
        f = $fopen("acc.txt", "r");
        while ($fscanf(f, "%s %h %h %h\n", op, x, m, d) == 4) case (op)
            "W": acc(1, x, 4'(m), d);
            "R": begin acc(0, x, 4'(m), 0); reads++;                                       // as without the ports
                for (int b = 0; b < 4; b++) if (m[b] && ra[8*b +: 8] !== rb[8*b +: 8]) begin bad++; if (bad < 6) $display("read %x be %x: %x, without the ports %x", x, m, ra, rb); break; end end
            "E": begin acc(0, x, 4'(m), 0); reads++;                                       // a known value
                for (int b = 0; b < 4; b++) if (m[b] && ra[8*b +: 8] !== d[8*b +: 8]) begin bad++; if (bad < 6) $display("read %x be %x: %x, expected %x", x, m, ra, d); break; end end
            default: ;
        endcase
        $display("%0d reads, %0d wrong", reads, bad); if (bad == 0 && reads > 100) $display("STORE PASS"); else $display("STORE FAIL"); $finish;
    end
endmodule
'''
# nds_top's names outside the block, for a source that has them: the I/O words' OR bus (RDZ), the boot loader's count (LDS)
OUT = (('RDZ', '    localparam bit RDZ = 0; wire wf_on = 1; logic [1:0] wf_vr;\n'),
       ('LDS', '    localparam bit LDS = 0; wire ld_st = 0, ld_z = 0; logic [12:1] wl_pa;\n'))
def accesses():
    L = []
    for l in open(ROOT / 'sim/ds/wifi_hg.txt'):
        t = l.split('#')[0].split()
        if len(t) >= 3: L.append(parse(t))
    n = len(L)
    def h(op, r, v=0):                                 # a halfword, on both halves as the CPU puts it
        L.append(f"{op} {0x04800000 + r:08x} {0xC if r & 2 else 3:x} {v * 0x10001:08x}")
    for pat in (0xFFFF, 0x5A5A):
        for r, m in REGS: h('W', r, pat & m); h('E', r, pat & m)
    for r, m in REGS: h('W', r, 0x5A5A & m)
    for r, m in REGS: h('E', r, 0x5A5A & m)
    h('W', 0x068, 0x0102)
    for i in range(123): h('W', 0x070, 0x1234 + 77 * i)
    for i in range(123): h('E', 0x4000 + 0x102 + 2 * i, 0x1234 + 77 * i)
    h('W', 0x058, 0x0102)
    for i in range(123): h('E', 0x060, 0x1234 + 77 * i)
    return L, n
def parse(t):
    # (recorded before bd8034690: a read came with all four bytes on. The ARM7's port now passes the load's own bytes, and
    # the game's loads here are halfwords)
    b = t[2] if t[0] == 'W' or t[2] != 'f' else 'c' if int(t[1], 16) & 2 else '3'
    return f"{t[0]} {t[1]} {b} {t[3] if len(t) > 3 else '0'}"
def run(src, d):
    m = re.search(r"begin : g_wifi_store\n(.*?)\n    end else begin : g_wifi_none", src, re.S)
    d.mkdir(); (d / 'tb.sv').write_text(TB.replace('@@', ''.join(d for k, d in OUT if k in m.group(1)) + m.group(1))); (d / 'acc.txt').write_text('\n'.join(ACC) + '\n')
    r = subprocess.run([V, '--binary', '--timing', '-j', '2', '-Wno-fatal', '-Wno-lint', '--top-module', 'tb', 'tb.sv'], cwd=d, capture_output=True, text=True)
    if r.returncode: return 'BUILD FAILED\n' + r.stderr[-1500:]
    return subprocess.run(['obj_dir/Vtb'], cwd=d, capture_output=True, text=True, timeout=300).stdout
ACC, N = accesses()
src = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / 'rtl/ds/nds_top.sv').read_text()
ok = True
with tempfile.TemporaryDirectory() as t:
    o = run(src, Path(t) / 'good'); print(f"{N} recorded accesses\n" + o.split('- tb.sv')[0].strip()); ok &= 'STORE PASS' in o
    if len(sys.argv) == 1:
        for i, (n, a, b) in enumerate(MUT):
            assert src.count(a) == 1, n
            o = run(src.replace(a, b), Path(t) / f'm{i}'); c = 'STORE FAIL' in o; ok &= c
            print(('caught: ' if c else 'MISSED: ') + n + ' | ' + o.strip().split('\n')[0][:110])
print('store_test: ' + ('PASS' if ok else 'FAIL')); sys.exit(not ok)
