// +sndrec=FILE [+sndrec_lo=ADDR +sndrec_hi=ADDR]: the sound engine's work, for tools beside the census's --spu-trace:
// O step left right (a sample), F step addr word (a fetch), W step addr word (a 32-byte line of lo..hi in main RAM changed; looked at every 32 samples, or +sndrec_every=N)
    int sr_f = 0, sr_m = 32, sr_step = 0, sr_lo = 0, sr_hi = 0; string sr_n; logic [31:0] sr_sh [0:16383]; bit sr_p = 0;
    initial if ($value$plusargs("sndrec=%s", sr_n)) begin
        sr_f = $fopen(sr_n, "w"); void'($value$plusargs("sndrec_every=%d", sr_m)); void'($value$plusargs("sndrec_lo=%h", sr_lo)); void'($value$plusargs("sndrec_hi=%h", sr_hi));
        foreach (sr_sh[i]) sr_sh[i] = 0;
    end
    always @(posedge dut.clk_sys) if (sr_f != 0 && !dut.rst_sys) begin
        sr_p <= dut.aud_pre;
        if (dut.ds.sn_req && dut.ds.sn_ack && !dut.ds.sn_we) $fwrite(sr_f, "F %0d %08x %08x\n", sr_step, dut.ds.sn_addr, dut.ds.sn_rdata);
        if (sr_p) begin
            sr_step++; $fwrite(sr_f, "O %0d %0d %0d\n", sr_step, $signed(dut.aud_l), $signed(dut.aud_r));
            if (sr_step % sr_m == 0) for (int l = sr_lo & ~31; l < sr_hi; l += 32) begin
                bit c; c = 0;
                for (int w = 0; w < 8; w++) begin
                    logic [31:0] v; v = {cram1.mem[(l & 32'h3FFFFF) / 4 + w], cram0.mem[(l & 32'h3FFFFF) / 4 + w]};
                    if (v !== sr_sh[(l - (sr_lo & ~31)) / 4 + w]) begin c = 1; sr_sh[(l - (sr_lo & ~31)) / 4 + w] = v; end
                end
                if (c) $fwrite(sr_f, "W %0d %08x %08x\n", sr_step, l, sr_sh[(l - (sr_lo & ~31)) / 4]);
            end
            if (sr_step % 256 == 0) $fflush(sr_f);
        end
    end
