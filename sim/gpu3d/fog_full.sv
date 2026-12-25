// gpu3d_pkg::fog_full against the fog density it stands for (gpu3d_fpass, 0.6.0's form: the product, the adder, a compare with 127),
// for every value of the registers they read: 2 x 2^7 x 2^7 x 2^17 = 2^32 cases
module fog_full_tb;
    longint unsigned n = 0, on = 0, bad = 0;
    initial begin
        for (int s = 0; s < 2; s++) for (int a = 0; a < 128; a++) for (int b = 0; b < 128; b++) for (int f = 0; f < 131072; f++) begin
            logic signed [16:0] fn_1, fn_0; logic signed [17:0] fn_d, fn_f; logic signed [35:0] fn_p; logic [7:0] dn, dens; logic old_mx, new_mx;
            fn_1 = 17'(b); fn_0 = 17'(a); fn_d = fn_1 - fn_0; fn_f = 18'(f); fn_p = fn_d * fn_f;
            dn = 8'(a) + fn_p[24:17];
            dens = s != 0 ? 8'(a) : dn;
            old_mx = dens >= 8'd127;
            new_mx = gpu3d_pkg::fog_full(1'(s), 7'(a), 7'(b), 17'(f));
            n++; if (new_mx) on++;
            if (new_mx !== old_mx || dens[7]) begin
                if (bad == 0) $display("spec %0d T0 %0d T1 %0d f %0d: density %0d, fog_full %0d", s, a, b, f, dens, new_mx);
                bad++;
            end
        end
        $display("fog_full: %0d cases, %0d of them full, %0d wrong: %s", n, on, bad, bad == 0 ? "PASS" : "FAIL");
        $finish;
    end
endmodule
