// +latelog: each late line as it happens (video frame, DS line): 2D (nds_disp stat_late, the line its job was busy with), 3D not
// rendered in time (lv_late) or not delivered by the ring (lv_under); and once a frame the 3D lines finished at line 0's display.
    bit ll_on; initial ll_on = $test$plusargs("latelog");
    reg [11:0] pq_k = 0;
    always @(posedge dut.clk_sys) if (ll_on && !dut.rst_sys && imp_frame >= 0) begin
        if (dut.stat_late) $display("LATE 2D frame %0d vcount %0d job line %0d engines busy bg %b obj %b", v_frames, dut.vcount, dut.ds.u_disp.q_line, dut.ds.u_disp.bg_busy, dut.ds.u_disp.obj_busy);
        if (dut.ds.g_3d.u_gpu3d.lv_late) $display("LATE 3D render frame %0d line %0d vcount %0d finished %0d", v_frames, dut.ds.g_3d.u_gpu3d.l3d_line, dut.vcount, dut.ds.g_3d.u_gpu3d.lv_fin);
        else if (dut.ds.g_3d.u_gpu3d.lv_under) $display("LATE 3D delivery frame %0d line %0d vcount %0d finished %0d", v_frames, dut.ds.g_3d.u_gpu3d.l3d_line, dut.vcount, dut.ds.g_3d.u_gpu3d.lv_fin);
        if (dut.ds.g_3d.u_gpu3d.frame_go) $display("3D frame_go frame %0d vcount %0d", v_frames, dut.vcount);
        if (dut.ds.line_start && dut.vcount == 0) $display("DS line 0 frame %0d: 3D lines finished %0d", v_frames, dut.ds.g_3d.u_gpu3d.lv_fin);
    end
    // +keyseq=FILE: lines "frame hexkeys" (video frames after the import's release, DS order, pressed = 1), each held until the next line
    integer kq_fd = 0, kq_n = -1; reg [11:0] kq_k; string kq_s;
    initial if ($value$plusargs("keyseq=%s", kq_s)) begin
        kq_fd = $fopen(kq_s, "r"); if (kq_fd == 0) $fatal(1, "keyseq: no file");
        if ($fscanf(kq_fd, "%d %h", kq_n, kq_k) != 2) kq_n = -1;
    end
    always @(v_frames) if (kq_n >= 0 && imp_frame >= 0 && v_frames >= imp_frame + kq_n) begin
        pq_k = kq_k; force dut.keys = pq_k; $display("KEYS frame %0d: %h", v_frames, pq_k);
        if ($fscanf(kq_fd, "%d %h", kq_n, kq_k) != 2) kq_n = -1;
    end
