// Fast Forward in the whole core (docs/results/fast-forward-20261227): +ffsel=N writes the Core Setting (1 Toggle, 2 Hold; with the
// other settings, in tb_ds_pocket.sv);
// +ffon=F +ffoff=G press SELECT + Y at output frames F and G (Hold: Y stays down from F to G, SELECT comes up),
// +ffagain=N repeats that N times, 3 frames apart; one line per output frame: the DS frames that
// passed, how many of them were drawn, the late lines of the 2D engines and of the output so far
integer ff_sel = 0, ff_a = 0, ff_b = 0, ff_rep = 0, ff_n = 0, ff_ds = 0, ff_dr = 0, ff_late = 0, ff_tot = 0;
initial begin void'($value$plusargs("ffsel=%d", ff_sel)); void'($value$plusargs("ffon=%d", ff_a)); void'($value$plusargs("ffoff=%d", ff_b)); void'($value$plusargs("ffagain=%d", ff_rep)); end
task ff_press(input bit hold);
    cont1_key[14] = 1'b1; #20us; cont1_key[7] = 1'b1; #100us;
    if (!hold) begin cont1_key[7] = 1'b0; #20us; end
    cont1_key[14] = 1'b0;
endtask
initial if (ff_a > 0) begin
    wait (ff_n == 1); if (dut.controls.ff_sel != ff_sel[1:0]) $fatal(1, "Fast Forward's setting is %0d, not %0d", dut.controls.ff_sel, ff_sel);
    for (int r = 0; r <= ff_rep; r++) begin
        wait (ff_n == ff_a + r * (ff_b - ff_a + 3)); ff_press(ff_sel == 2);
        wait (ff_n == ff_b + r * (ff_b - ff_a + 3)); if (ff_sel == 2) cont1_key[7] = 1'b0; else ff_press(0);
    end
end
always @(posedge dut.clk_sys) if (ff_a > 0 && dut.cache_ready) begin
    if (dut.ds.frame_start) begin ff_ds++; ff_tot++; if (!dut.ds.ff_skip) ff_dr++; end
    if (dut.stat_late) ff_late++;
    if (dut.frame_pulse) begin
        ff_n++;
        $display("ff output frame %0d: want %b on %b, DS frames %0d (drawn %0d), total %0d, 2D late %0d, output late %0d", ff_n, dut.ff_want, dut.ff_on, ff_ds, ff_dr, ff_tot, ff_late, dut.underruns);
        ff_ds = 0; ff_dr = 0;
    end
end
// the shortcut's way, at each change: the setting in the bridge's and the bus clock, the buttons, the combo, the switch
reg [8:0] ff_w = '1; wire [8:0] ff_wn = {dut.set_a[14:13], dut.controls.ff_sel[1:0], cont1_key[7], cont1_key[14], dut.controls.yc, dut.ctl_ff, dut.ff_want};
always @(posedge dut.clk_sys) if (ff_a > 0 && ff_wn !== ff_w) begin ff_w <= ff_wn; $display("[%0t] ff way: setting %0d -> %0d, START %b SELECT %b, combo %b, switch %b, want %b", $time, ff_wn[8:7], ff_wn[6:5], ff_wn[4], ff_wn[3], ff_wn[2], ff_wn[1], ff_wn[0]); end
