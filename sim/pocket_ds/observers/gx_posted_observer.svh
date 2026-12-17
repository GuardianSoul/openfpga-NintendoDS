// Passive exact03ff observer. Include inside tb_ds_pocket; +gxfeedprof enables.
// All samples are pre-NBA SYS edges. No DUT writes, delays, asserts or oracles.
bit gxf_on = 0;
initial gxf_on = $test$plusargs("gxfeedprof");
wire gxf_reset = dut.rst_sys;
wire gxf_dma_owned = dut.ds.u_fab.st != 3'd0 && dut.ds.u_fab.mst == 2'd0;
wire gxf_dma_grant = dut.ds.u_fab.st == 3'd0 && dut.ds.u_fab.grant[0];
wire gxf_fast_grant = gxf_dma_grant && dut.ds.u_fab.dm_unit && dut.ds.u_fab.ugx &&
                     !dut.ds.u_fab.dm_we && dut.ds.u_fab.dm_addr[31:24] == 8'h02;
bit gxf_ack_live = 0, gxf_span_live = 0, gxf_unit_fast = 0;
longint gxf_cycle = 0, gxf_t0 = 0, gxf_window_t0 = 0;
integer gxf_frame = -1;
wire gxf_fast_owned = gxf_dma_owned && gxf_ack_live && gxf_unit_fast;
wire gxf_pregrant = dut.ds.u_fab.dm_req && !gxf_ack_live && !gxf_dma_grant;
wire gxf_fast_pregrant = gxf_pregrant && dut.ds.u_fab.dm_unit && dut.ds.u_fab.ugx &&
                        !dut.ds.u_fab.dm_we && dut.ds.u_fab.dm_addr[31:24] == 8'h02;
wire gxf_post_go = gxf_fast_owned && dut.ds.u_fab.st == 3'd1 &&
                   dut.ds.u_fab.tgt == 4'd7 && dut.ds.u_fab.ugw;
wire gxf_post_wait = gxf_post_go && !dut.ds.dx_ready;
wire gxf_released = dut.ds.g_3d.u_gpu3d.u_geom.u_front.g_spill.ul != 0;
wire gxf_resident_safe = dut.ds.g_3d.u_gpu3d.u_geom.u_front.g_spill.occ >
                        10'(dut.ds.g_3d.u_gpu3d.u_geom.u_front.g_spill.w1) +
                        10'(dut.ds.g_3d.u_gpu3d.u_geom.u_front.g_spill.w2);
longint gxf_cycles, gxf_reset_cycles, gxf_idle_cycles, gxf_other_owned, gxf_owned_cycles, gxf_fast_cycles;
longint gxf_state[8], gxf_fast_state[8], gxf_producer_state[7], gxf_go_phase[6];
longint gxf_grants, gxf_fast_grants, gxf_acks, gxf_fast_acks, gxf_done, gxf_fast_done;
longint gxf_retire_span, gxf_fast_retire_span, gxf_return_span, gxf_fast_return_span;
longint gxf_pregrant_cycles, gxf_fast_pregrant_cycles, gxf_missing_live_ack, gxf_reset_aborts;
longint gxf_wait_release_resident[4];
// These predicates overlap. Never sum them as blocked time or causal credit.
longint gxf_overlap[16];
task automatic gxf_clear_window;
 gxf_cycles=0;gxf_reset_cycles=0;gxf_idle_cycles=0;gxf_other_owned=0;gxf_owned_cycles=0;gxf_fast_cycles=0;
 for(integer k=0;k<8;k++)begin gxf_state[k]=0;gxf_fast_state[k]=0;end
 for(integer k=0;k<7;k++)gxf_producer_state[k]=0;
 for(integer k=0;k<6;k++)gxf_go_phase[k]=0;
 for(integer k=0;k<4;k++)gxf_wait_release_resident[k]=0;
 for(integer k=0;k<16;k++)gxf_overlap[k]=0;
 gxf_grants=0;gxf_fast_grants=0;gxf_acks=0;gxf_fast_acks=0;gxf_done=0;gxf_fast_done=0;
 gxf_retire_span=0;gxf_fast_retire_span=0;gxf_return_span=0;gxf_fast_return_span=0;
 gxf_pregrant_cycles=0;gxf_fast_pregrant_cycles=0;gxf_missing_live_ack=0;gxf_reset_aborts=0;
endtask
task automatic gxf_emit_window(input bit partial);
 longint total_states,total_fast,total_go,total_post;
 total_states=0;total_fast=0;total_go=0;total_post=0;
 for(integer k=0;k<8;k++)begin total_states+=gxf_state[k];total_fast+=gxf_fast_state[k];end
 for(integer k=0;k<6;k++)total_go+=gxf_go_phase[k];
 for(integer k=0;k<4;k++)total_post+=gxf_wait_release_resident[k];
 $display("gxfeed frame=%0d partial=%0d window_begin=%0d window_end=%0d cycles=%0d reset=%0d idle=%0d other_owned=%0d dma_owned=%0d fast_owned=%0d cover_delta=%0d state_delta=%0d fast_state_delta=%0d go_delta=%0d post_partition_delta=%0d ack_carry=%0d return_carry=%0d",gxf_frame,partial,gxf_window_t0,gxf_cycle,gxf_cycles,gxf_reset_cycles,gxf_idle_cycles,gxf_other_owned,gxf_owned_cycles,gxf_fast_cycles,gxf_cycles-gxf_reset_cycles-gxf_idle_cycles-gxf_other_owned-gxf_owned_cycles,total_states-gxf_owned_cycles,total_fast-gxf_fast_cycles,total_go-gxf_fast_state[1],total_post-gxf_go_phase[3],gxf_ack_live,gxf_span_live);
 for(integer k=0;k<8;k++)$display("gxfeed frame=%0d partial=%0d state=%0d all_dma=%0d fast_gx=%0d",gxf_frame,partial,k,gxf_state[k],gxf_fast_state[k]);
 for(integer k=0;k<7;k++)$display("gxfeed frame=%0d partial=%0d producer_state=%0d cycles=%0d",gxf_frame,partial,k,gxf_producer_state[k]);
 $display("gxfeed frame=%0d partial=%0d grants=%0d fast_grants=%0d acks=%0d fast_acks=%0d returns_idle=%0d fast_returns_idle=%0d grant_ack_SYS=%0d fast_grant_ack_SYS=%0d grant_idle_SYS=%0d fast_grant_idle_SYS=%0d pregrant=%0d fast_pregrant=%0d missing_live_ack=%0d reset_aborts=%0d",gxf_frame,partial,gxf_grants,gxf_fast_grants,gxf_acks,gxf_fast_acks,gxf_done,gxf_fast_done,gxf_retire_span,gxf_fast_retire_span,gxf_return_span,gxf_fast_return_span,gxf_pregrant_cycles,gxf_fast_pregrant_cycles,gxf_missing_live_ack,gxf_reset_aborts);
 $display("gxfeed frame=%0d partial=%0d fast_GO_src_hit=%0d src_miss=%0d src_pw_wait=%0d post_wait=%0d post_accept=%0d other=%0d",gxf_frame,partial,gxf_go_phase[0],gxf_go_phase[1],gxf_go_phase[2],gxf_go_phase[3],gxf_go_phase[4],gxf_go_phase[5]);
 for(integer k=0;k<4;k++)$display("gxfeed frame=%0d partial=%0d blocked_post_release_resident=%0d cycles=%0d",gxf_frame,partial,k,gxf_wait_release_resident[k]);
 for(integer k=0;k<16;k++)$display("gxfeed frame=%0d partial=%0d overlap_id=%0d cycles=%0d",gxf_frame,partial,k,gxf_overlap[k]);
endtask
always @(posedge dut.clk_sys) if(gxf_on)begin
 // Flush before counting the edge into the new frame. Metadata spans frames.
 if(gxf_frame<0)begin gxf_clear_window();gxf_frame=v_frames;gxf_window_t0=gxf_cycle;end
 else if(v_frames!=gxf_frame)begin gxf_emit_window(0);gxf_clear_window();gxf_frame=v_frames;gxf_window_t0=gxf_cycle;end
 gxf_cycles++;gxf_cycle++;
 if(gxf_reset)begin
  gxf_reset_cycles++;if(gxf_ack_live||gxf_span_live)gxf_reset_aborts++;
  gxf_ack_live=0;gxf_span_live=0;gxf_unit_fast=0;
 end else begin
  // Coverage and state bins are disjoint; overlap bins below are not.
  if(dut.ds.u_fab.st==3'd0)gxf_idle_cycles++;
  else if(gxf_dma_owned)gxf_owned_cycles++;else gxf_other_owned++;
  if(gxf_dma_owned)gxf_state[dut.ds.u_fab.st]++;
  if(gxf_fast_owned)begin
   gxf_fast_cycles++;gxf_fast_state[dut.ds.u_fab.st]++;
   if(dut.ds.u_fab.st==3'd1)begin
    if(gxf_post_go)begin if(dut.ds.dx_ready)gxf_go_phase[4]++;else gxf_go_phase[3]++;end
    else if(dut.ds.u_fab.tgt==4'd1 &&dut.ds.u_fab.u&&!dut.ds.u_fab.we&&!dut.ds.u_fab.blk)begin
     if(dut.ds.u_fab.pw_v)gxf_go_phase[2]++;
     else if(dut.ds.u_fab.lb_hit)gxf_go_phase[0]++;else gxf_go_phase[1]++;
    end else gxf_go_phase[5]++;
   end
  end
  if(dut.ds.u_sys.u_dma.est<7)gxf_producer_state[dut.ds.u_sys.u_dma.est]++;
  if(gxf_pregrant)gxf_pregrant_cycles++;
  if(gxf_fast_pregrant)gxf_fast_pregrant_cycles++;
  if(gxf_fast_pregrant&&dut.ds.u_fab.st!=0)gxf_overlap[0]++;
  if(gxf_fast_pregrant&&dut.ds.u_fab.sd_busy)gxf_overlap[1]++;
  if(gxf_fast_pregrant&&dut.ds.u_fab.ra_busy)gxf_overlap[2]++;
  if(gxf_fast_pregrant&&dut.ds.u_fab.pc_hold)gxf_overlap[3]++;
  if(gxf_post_wait)begin
   gxf_wait_release_resident[{gxf_released,gxf_resident_safe}]++;
   if(dut.ds.g_3d.u_gpu3d.g_busy)gxf_overlap[4]++;
   if(dut.ds.g_3d.u_gpu3d.g_wait)gxf_overlap[5]++;
   if(dut.ds.g_3d.u_gpu3d.g_busy&&dut.ds.g_3d.u_gpu3d.g_wait)gxf_overlap[6]++;
   if(dut.ds.g_3d.u_gpu3d.g_req)gxf_overlap[7]++;
   if(dut.ds.g_3d.u_gpu3d.g_dx)gxf_overlap[8]++;
   if(dut.ds.g_3d.u_gpu3d.g_rd)gxf_overlap[9]++;
   if(dut.ds.g_3d.u_gpu3d.u_geom.u_front.gx_stall)gxf_overlap[10]++;
   if(dut.ds.g_3d.u_gpu3d.u_geom.u_front.sp_full)gxf_overlap[11]++;
   if(dut.ds.g_3d.u_gpu3d.u_geom.u_front.e_pop)gxf_overlap[12]++;
  end
  if(gxf_post_go&&dut.ds.dx_valid&&dut.ds.dx_ready)gxf_overlap[13]++;
  if(dut.ds.g_3d.u_gpu3d.g_busy&&dut.ds.g_3d.u_gpu3d.g_wait)gxf_overlap[14]++;
  if(dut.ds.g_3d.u_gpu3d.g_busy)gxf_overlap[15]++;
  // Grant-to-ack and grant-to-IDLE are distinct. Charge spans at their end;
  // retain t0/fast metadata across video boundaries, with carry flags above.
  if(dut.ds.u_fab.dm_ack)begin
   if(gxf_ack_live)begin
    gxf_acks++;gxf_retire_span+=gxf_cycle-gxf_t0;
    if(gxf_unit_fast)begin gxf_fast_acks++;gxf_fast_retire_span+=gxf_cycle-gxf_t0;end
   end else gxf_missing_live_ack++;
  end
  if(gxf_span_live&&dut.ds.u_fab.st==3'd0)begin
   gxf_done++;gxf_return_span+=gxf_cycle-gxf_t0;
   if(gxf_unit_fast)begin gxf_fast_done++;gxf_fast_return_span+=gxf_cycle-gxf_t0;end
  end
  // Update observer metadata only after all predicates use their old values.
  if(dut.ds.u_fab.dm_ack)gxf_ack_live=0;
  if(gxf_span_live&&dut.ds.u_fab.st==3'd0)gxf_span_live=0;
  if(gxf_dma_grant)begin gxf_ack_live=1;gxf_span_live=1;gxf_unit_fast=gxf_fast_grant;gxf_t0=gxf_cycle;gxf_grants++;if(gxf_fast_grant)gxf_fast_grants++;end
 end
end
final if(gxf_on&&gxf_frame>=0&&gxf_cycles!=0)gxf_emit_window(1);
