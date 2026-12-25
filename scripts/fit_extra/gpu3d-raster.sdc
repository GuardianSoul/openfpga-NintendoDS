create_clock -name clk_2x -period [expr {PERIOD / 2.0}] [get_ports clk_2x]
derive_clock_uncertainty
# the pumped blocks' paths as the chip times them (scripts/build_ds.sh, copied; #4315 and #4319 ran without them)
set clk_sys clk
set clk_2x clk_2x
set_multicycle_path -setup -end 2 -from [get_clocks $clk_sys] -to [get_clocks $clk_2x]
set_multicycle_path -hold -end 1 -from [get_clocks $clk_sys] -to [get_clocks $clk_2x]
# GX RF B alone holds the nominal read output through the intervening
# write. Those B-to-system paths get a full operand cycle. The buffered
# write and the phase toggle must meet the next 2x edge.
set gx_rf_phase [get_registers -nowarn {*gpu3d_gxrf:g_rf_pump.u_rf|phase_q*}]
# GX_RF_W2: port A pumped too: its second write's registers (we2_q, wa2_q, wd2_q) launch the middle-edge write as
# port B's do, and port A's read output holds through it as port B's does
set gx_rf_mid [get_registers -nowarn {*gpu3d_gxrf:g_rf_pump.u_rf|sys_phase* *gpu3d_gxrf:g_rf_pump.u_rf|wa_q* *gpu3d_gxrf:g_rf_pump.u_rf|wd_q* *gpu3d_gxrf:g_rf_pump.u_rf|we_q* *gpu3d_gxrf:g_rf_pump.u_rf|wa2_q* *gpu3d_gxrf:g_rf_pump.u_rf|wd2_q* *gpu3d_gxrf:g_rf_pump.u_rf|we2_q*}]
set gx_rf_b [get_registers -nowarn {*gpu3d_gxrf:g_rf_pump.u_rf|*~portb_*}]
set gx_rf_a2 [get_registers -nowarn {*gpu3d_gxrf:g_rf_pump.u_rf|*~porta_*}]
set gx_phase_n [get_collection_size $gx_rf_phase]
set gx_nmid [get_collection_size $gx_rf_mid]
set gx_nb [get_collection_size $gx_rf_b]
if {$gx_phase_n != 0 || $gx_nmid != 0 || $gx_nb != 0} {
  if {$gx_phase_n < 1 || $gx_nmid < 45 || $gx_nb < 7} {
    error "GX RF timing endpoints missing: $gx_phase_n phase, $gx_nmid half-cycle launch, $gx_nb B launch"
  }
  post_message -type info "GX RF paths: $gx_phase_n phase, $gx_nmid half-cycle launch, $gx_nb B launch"
  set_multicycle_path -setup -end 1 -from $gx_rf_mid -to [get_clocks $clk_2x]
  set_multicycle_path -hold -end 0 -from $gx_rf_mid -to [get_clocks $clk_2x]
  set_multicycle_path -setup -start 2 -from $gx_rf_b -to [get_clocks $clk_sys]
  set_multicycle_path -hold -start 1 -from $gx_rf_b -to [get_clocks $clk_sys]
  # GX_RF_W2: port A is clk_2x's only when the second write is built (its registers we2_q.. exist; without it port A is
  # clk_sys's and its paths keep their single cycle)
  set gx_rf_w2 [get_registers -nowarn {*gpu3d_gxrf:g_rf_pump.u_rf|we2_q* *gpu3d_gxrf:g_rf_pump.u_rf|wa2_q*}]
  if {[get_collection_size $gx_rf_w2] != 0 && [get_collection_size $gx_rf_a2] != 0} {
    set_multicycle_path -setup -start 2 -from $gx_rf_a2 -to [get_clocks $clk_sys]
    set_multicycle_path -hold -start 1 -from $gx_rf_a2 -to [get_clocks $clk_sys]
  }
  post_message -type info "GX RF second write: [get_collection_size $gx_rf_w2] registers, port A launch [get_collection_size $gx_rf_a2]"
}
# The lighting unit on clk_2x (gpu3d_gxlight2): its start is taken at the middle edge, half a clk_sys cycle after it is launched; what
# else clk_sys launches for it is steady for a whole cycle before it is read (the multicycle above)
set gx_lu2 [get_registers -nowarn {*gpu3d_gxlight2:g_lu.u_light|start_q*}]
if {[get_collection_size $gx_lu2] != 0} {
  set_multicycle_path -setup -end 1 -from $gx_lu2 -to [get_clocks $clk_2x]
  set_multicycle_path -hold -end 0 -from $gx_lu2 -to [get_clocks $clk_2x]
} elseif {[get_collection_size [get_registers -nowarn {*gpu3d_gxlight2:g_lu.u_light|*}]] != 0} {
  error "GX lighting unit: its start register is missing"
}
post_message -type info "GX lighting unit on clk_2x: [get_collection_size $gx_lu2] start register(s)"
