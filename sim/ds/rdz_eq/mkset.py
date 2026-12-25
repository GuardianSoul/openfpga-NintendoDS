#!/usr/bin/env python3
# mkset.py TB_FAB_TM: the fabric bench with the DMA set (claude/next-mem) on the new side; mktb.py and mkall.py copy the new side's
# parameters to the reference. DMA_IOF 5, DMA_UALL and DMA_PACE come as run.sh's parameters (DSET=1). The set's inputs are random too.
import sys
s = open(sys.argv[1]).read()
def rep(a, b, n):
    global s
    assert s.count(a) == n, (s.count(a), a)
    s = s.replace(a, b)
rep('    nds_fabric #(', '    nds_fabric #(.BLK_ST(3), .DMA_WG(1), .A9_WG(7), .DMA_VRP(5), .DMA_PCR(24), ', 1)
rep('.vr_ack, .vr_rdata,', '.vr_ack, .vr_rv(vr_rvx), .vr_wack(vr_wax), .vr_rdata,', 2)
rep('.dm_req, .dm_we,', '.dm_req, .dm_pair(dm_pairx), .dm_we,', 2)
# (sys_dma: m_unit only in its read state, m_we only in its write state)
rep('dm_unit && (UALL != 0 || ', 'dm_unit && !dm_we && (UALL != 0 || ', 2)
rep('    logic [31:0] vr_rdata;', '''    logic [31:0] vr_rdata;
    logic vr_rvx, vr_wax, dm_pairx;
    always @(negedge clk) begin vr_rvx <= $urandom % 4 == 0; vr_wax <= 1'($urandom); dm_pairx <= $urandom % 4 == 0; end''', 1)
sys.stdout.write(s)
