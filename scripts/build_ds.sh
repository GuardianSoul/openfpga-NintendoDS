#!/usr/bin/env bash
# Full-chip Pocket build of the DS core, NDS (docs/phase2-integration.md):
#   scripts/build_ds.sh OUTDIR SEED
# Generates a Quartus project from
# rtl/ds, rtl/arm, rtl/sys, rtl/gpu2d, rtl/pocket, rtl/mem and the APF shell
# in rtl/apf, runs map/fit/asm/sta, requires non-negative slack for every
# analysis and corner, and packages OUTDIR/package/NDS.zip. Writes
# OUTDIR/result.txt.
# Run it only through the Jenkins nds-fit job (TARGET=ds, docs/fitting.md):
# never start Quartus by hand on a fit node. The one exception is the
# pre-queue gate (tools/ds/prequeue.py, DS_PREQUEUE=1), which runs
# quartus_map and a post-map read of the SDC only, never while a psx-fit
# build waits for the node.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
out=$1 seed=$2
# Check the complete source before paying for synthesis; Verilator alone
# accepts module-scope/generate constructs rejected by Quartus Standard.
python3 "$root/tools/ds/qlint.py"
# Quartus-settings experiments ride on the seed (the Jenkins job passes only
# TARGET and SEED): a trailing "a" = OPTIMIZATION_MODE "AGGRESSIVE AREA",
# "p" = HIGH PERFORMANCE EFFORT plus ALM_REGISTER_PACKING_EFFORT HIGH,
# "r" (with either) = ALLOW_ANY_RAM_SIZE_FOR_RECOGNITION ON,
# "k" = ALM_REGISTER_PACKING_EFFORT HIGH in any mode,
# "R" / "P" / "N" = aggressive routability / placement effort x4 / no duplication,
# "s" = AUTO_RESOURCE_SHARING ON plus MUX_RESTRUCTURE ON,
# "h" = AUTO_SHIFT_REGISTER_RECOGNITION ALWAYS,
# "m" = STATE_MACHINE_PROCESSING "MINIMAL BITS" (binary FSM encoding, not one-hot),
# "i" = OPTIMIZATION_TECHNIQUE AREA on the blocks with timing slack only
#       (raster, 2D, sound, system; not geometry, whose timing is tight; #201: raster -240 ALMs, slack kept)
# "I" = as "i", also on the display controller, geometry, the CPUs and nds_disp's
#       own logic (nds_disp, gpu3d_geom, arm_cpu)
#       (i and I only matter without "a": AGGRESSIVE AREA already makes the
#       global Optimization Technique Area, so #507 = 1asI came out identical
#       to #502 = 1as; #201's -240 ALMs was against the Balanced default)
# "w" = ADV_NETLIST_OPT_SYNTH_WYSIWYG_REMAP ON (resynthesise WYSIWYG primitives)
# "c" = PHYSICAL_SYNTHESIS_COMBO_LOGIC_FOR_AREA ON
# "t" = SYNTH_TIMING_DRIVEN_SYNTHESIS OFF, "d" = DSP_BLOCK_BALANCING "DSP BLOCKS",
# "e" = REMOVE_REDUNDANT_LOGIC_CELLS ON, "u" = AUTO_RAM_TO_LCELL_CONVERSION OFF
# "q" = physical synthesis for timing (combo, retiming, duplication) + router timing MAXIMUM
# (openfpga-PlayStation's --pack-high), e.g. SEED=3a
qmode=${seed//[0-9]/}
seed=${seed%%[!0-9]*}
top=apf_top
apf=$root/rtl/apf
mkdir -p "$out/apf"
# the boot ROM (sw/boot/bootrom.bin, checked in: the fit nodes have no ARM
# toolchain; `make bootrom-check` keeps it equal to the sources), as a MIF
python3 - "$root/sw/boot/bootrom.bin" "$out/bootrom.mif" <<'PY'
import struct, sys
d = open(sys.argv[1], 'rb').read()
d += b'\0' * (8192 - len(d))
w = struct.unpack('<2048I', d)
with open(sys.argv[2], 'w') as f:
    f.write('DEPTH = 2048;\nWIDTH = 32;\nADDRESS_RADIX = HEX;\nDATA_RADIX = HEX;\nCONTENT\nBEGIN\n')
    for i, v in enumerate(w):
        f.write('%03X : %08X;\n' % (i, v))
    f.write('END;\n')
PY
cd "$out"

now=$(date -u +%Y%m%d%H%M%S)
cat > apf/build_id.mif <<MIF
DEPTH = 256;
WIDTH = 32;
ADDRESS_RADIX = HEX;
DATA_RADIX = HEX;
CONTENT
BEGIN
   0E0 : ${now:0:8};
   0E1 : 00${now:8:6};
   0E2 : $(printf '%08x' $((RANDOM << 16 | RANDOM)));
END;
MIF

echo "PROJECT_REVISION = \"$top\"" > $top.qpf
{
  grep '^set_' "$apf/pocket.tcl" | grep -v -e SCRIPT_FILE -e QIP_FILE -e ENABLE_SIGNALTAP
  echo "set_global_assignment -name TOP_LEVEL_ENTITY $top"
  echo 'set_global_assignment -name PROJECT_OUTPUT_DIRECTORY output_files'
  echo 'set_global_assignment -name NUM_PARALLEL_PROCESSORS ALL'
  echo "set_global_assignment -name SEED $seed"
  # registers power up as declared: with "don't care" Quartus ignored initial
  # values and made set-only flags constants (#55)
  echo 'set_global_assignment -name ALLOW_POWER_UP_DONT_CARE OFF'
  echo 'set_global_assignment -name SDC_FILE ds.sdc'
  echo 'set_global_assignment -name MIF_FILE apf/build_id.mif'
  echo 'set_global_assignment -name MIF_FILE bootrom.mif'
  # the two high fan-out resets on global lines (#817: on local routing they
  # took a LAB input in every LAB they reach; LAB input limits cost 400 ALMs)
  echo 'set_instance_assignment -name GLOBAL_SIGNAL "GLOBAL CLOCK" -to "core_top:ic|rst_sys_s[2]"'
  echo 'set_instance_assignment -name GLOBAL_SIGNAL "GLOBAL CLOCK" -to "core_top:ic|nds_top:ds|cpu_rst_q"'
  # fabric registers kept out of DSP input registers: the fitter packs them there for setup, where the DSP's
  # clock tap is ~0.5 ns after the LAB flops' and the predecessor (a duplicate placed by the DSP) is ~0.45 ns
  # away, a hold the router cannot pad (#2037 sound p_l -0.082, #2039 raster r6_dn -0.083 at the fast corner;
  # #502/#492 before; (* preserve *) does not stop it)
  echo 'set_instance_assignment -name QII_AUTO_PACKED_REGISTERS OFF -to "*gpu3d_raster:u_raster|g_drec.r6_dn*"'
  echo 'set_instance_assignment -name QII_AUTO_PACKED_REGISTERS OFF -to "*nds_audio_interp:audio_interp|p_l*"'
  echo 'set_instance_assignment -name QII_AUTO_PACKED_REGISTERS OFF -to "*nds_audio_interp:audio_interp|p_r*"'
  # the edge units without resource sharing (the "s" modes turn it on globally): X_L2's xmin/xmax/xl adders and
  # X_E's dx sum are in exclusive states, and sharing one chain put the vertex RAM's compare in front of dx's adder
  # (#2041 1asR: u_vtx vm_q[1] -> LessThan5 -> xmax -> Add10 -> di -> Add18 -> dx[30], -0.007 ns at slow 0C)
  echo 'set_instance_assignment -name AUTO_RESOURCE_SHARING OFF -to "*|gpu3d_edge:*"'
  # nds_pll_ds's main clocks on the first output counters (the Pocket Saturn core's lock: Y4-Y8 add ~0.55 ns of
  # insertion delay, skew on every crossing): clk_sys (general[5]) on Y0, clk_mem (general[1]) on Y2; #1983 had
  # clk_sys on Y5. The PSRAM pin paths cross clk_sys -> clk_mem (comb5: 15 of 18 fits failed there)
  echo 'set_location_assignment PLLOUTPUTCOUNTER_X54_Y0_N1 -to "core_top:ic|nds_pll_ds:core_pll|altera_pll:pll|general[5].gpll~PLL_OUTPUT_COUNTER"'
  echo 'set_location_assignment PLLOUTPUTCOUNTER_X54_Y2_N1 -to "core_top:ic|nds_pll_ds:core_pll|altera_pll:pll|general[1].gpll~PLL_OUTPUT_COUNTER"'
  # clk_sys_e (A9_ITCLK) beside clk_sys on Y1, so its insertion delay is clk_sys's and the phase alone sets its lead
  # (unplaced: the I-tag -> q_w skew swung from -2.2 ns, #3462, to -0.45 ns, #3467, against -1.23 on one clock)
  echo 'set_location_assignment PLLOUTPUTCOUNTER_X54_Y1_N1 -to "core_top:ic|nds_pll_ds:core_pll|altera_pll:pll|general[8].gpll~PLL_OUTPUT_COUNTER"'
  case "$qmode" in
    *a*) echo 'set_global_assignment -name OPTIMIZATION_MODE "AGGRESSIVE AREA"' ;;
    *p*) echo 'set_global_assignment -name OPTIMIZATION_MODE "HIGH PERFORMANCE EFFORT"'
         echo 'set_global_assignment -name ALM_REGISTER_PACKING_EFFORT HIGH' ;;
    *)   echo 'set_global_assignment -name OPTIMIZATION_MODE "HIGH PERFORMANCE EFFORT"' ;;
  esac
  # "r": small register arrays may become RAM (MLAB) too
  case "$qmode" in *r*) echo 'set_global_assignment -name ALLOW_ANY_RAM_SIZE_FOR_RECOGNITION ON' ;; esac
  # area experiments for the full core (#182: register-only ALMs are the excess)
  case "$qmode" in *k*) echo 'set_global_assignment -name ALM_REGISTER_PACKING_EFFORT HIGH' ;; esac
  # LAB-input fan-in experiments (#822: 360 ALMs lost to LAB input limits):
  # "R" = aggressive routability, "P" = placement effort x4, "N" = no fitter
  # logic or register duplication
  case "$qmode" in *R*) echo 'set_global_assignment -name FITTER_AGGRESSIVE_ROUTABILITY_OPTIMIZATION ALWAYS' ;; esac
  case "$qmode" in *P*) echo 'set_global_assignment -name PLACEMENT_EFFORT_MULTIPLIER 4.0' ;; esac
  case "$qmode" in *N*) echo 'set_global_assignment -name LOGIC_CELL_INSERTION_LOGIC_DUPLICATION OFF'
                        echo 'set_global_assignment -name AUTO_REGISTER_DUPLICATION OFF' ;; esac
  case "$qmode" in *s*) echo 'set_global_assignment -name AUTO_RESOURCE_SHARING ON'
                        echo 'set_global_assignment -name MUX_RESTRUCTURE ON' ;; esac
  case "$qmode" in *h*) echo 'set_global_assignment -name AUTO_SHIFT_REGISTER_RECOGNITION ALWAYS' ;; esac
  case "$qmode" in *m*) echo 'set_global_assignment -name STATE_MACHINE_PROCESSING "MINIMAL BITS"' ;; esac
  case "$qmode" in *i*)
    for e in gpu3d_raster:u_raster gpu2d:u_gpu2d sound:g_snd.u_snd nds_sys:u_sys; do
      echo "set_instance_assignment -name OPTIMIZATION_TECHNIQUE AREA -to \"*|$e\""
    done ;;
  esac
  case "$qmode" in *I*)
    for e in gpu3d_raster:u_raster nds_disp:u_disp sound:g_snd.u_snd nds_sys:u_sys gpu3d_geom:u_geom arm_cpu:u_cpu; do
      echo "set_instance_assignment -name OPTIMIZATION_TECHNIQUE AREA -to \"*|$e\""
    done ;;
  esac
  case "$qmode" in *w*) echo 'set_global_assignment -name ADV_NETLIST_OPT_SYNTH_WYSIWYG_REMAP ON' ;; esac
  case "$qmode" in *c*) echo 'set_global_assignment -name PHYSICAL_SYNTHESIS_COMBO_LOGIC_FOR_AREA ON' ;; esac
  # "t": synthesis not timing-driven (no logic duplicated for speed); "d": let
  # Quartus balance arithmetic into the free DSP blocks; "e": remove redundant
  # logic cells; "u": no automatic RAM-to-logic conversion of small RAMs
  case "$qmode" in *t*) echo 'set_global_assignment -name SYNTH_TIMING_DRIVEN_SYNTHESIS OFF' ;; esac
  case "$qmode" in *d*) echo 'set_global_assignment -name DSP_BLOCK_BALANCING "DSP BLOCKS"' ;; esac
  case "$qmode" in *e*) echo 'set_global_assignment -name REMOVE_REDUNDANT_LOGIC_CELLS ON' ;; esac
  case "$qmode" in *u*) echo 'set_global_assignment -name AUTO_RAM_TO_LCELL_CONVERSION OFF' ;; esac
  # "q": timing closure when the chip is nearly full: physical synthesis
  # (combinational resynthesis, register retiming and duplication) and the
  # router's maximum timing effort; costs a little area
  case "$qmode" in *q*) echo 'set_global_assignment -name PHYSICAL_SYNTHESIS_COMBO_LOGIC ON'
                        echo 'set_global_assignment -name PHYSICAL_SYNTHESIS_REGISTER_RETIMING ON'
                        echo 'set_global_assignment -name PHYSICAL_SYNTHESIS_REGISTER_DUPLICATION ON'
                        echo 'set_global_assignment -name ROUTER_TIMING_OPTIMIZATION_LEVEL MAXIMUM' ;; esac
  for f in apf_top.v common.v io_bridge_peripheral.v io_pad_controller.v mf_ddio_bidir_12.v mf_datatable.v \
           core_bridge_cmd_lean.v mf_audio_pll.v mf_audio_pll_0002.v; do
    echo "set_global_assignment -name VERILOG_FILE \"$apf/$f\""
  done
  echo "set_global_assignment -name SYSTEMVERILOG_FILE \"$apf/sound_i2s.sv\""
  echo "set_global_assignment -name SYSTEMVERILOG_FILE \"$root/rtl/apf/nds_dt_sdp.sv\""
  for f in psx_sdram_ctrl.sv psx_pq_psram.sv; do
    echo "set_global_assignment -name SYSTEMVERILOG_FILE \"$root/rtl/mem/$f\""
  done
  for f in arm/arm_pkg.sv arm/arm_regfile.sv arm/arm_mul.sv arm/arm_thumb.sv arm/arm_core.sv arm/arm9_core.sv arm/arm7_ds.sv arm/arm9_ram.sv \
           arm/arm9_mem.sv arm/arm_cpu.sv arm/cdc_req.sv arm/cdc_fifo.sv arm/cdc_a7.sv arm/cpu_domain.sv \
           ds/nds_dsp_add.sv sys/sys_ram.sv sys/sys_irq.sv sys/sys_timers.sv sys/sys_ipc.sv sys/sys_math.sv sys/sys_dma.sv sys/nds_sys.sv \
           gpu2d/gpu2d_pkg.sv gpu2d/gpu2d_ram.sv gpu2d/gpu2d_cache.sv gpu2d/gpu2d_bg.sv gpu2d/gpu2d_obj.sv gpu2d/gpu2d.sv \
           ds/nds_ram.sv ds/nds_lcache.sv ds/nds_arm7_port.sv ds/nds_arm7_port_min.sv ds/nds_fabric.sv ds/nds_vram.sv ds/nds_io.sv ds/nds_disp_refs.sv ds/nds_disp.sv \
           sound/sound_ram.sv sound/sound.sv \
           gpu3d/gpu3d_pkg.sv gpu3d/gpu3d_div4.sv gpu3d/gpu3d_ram.sv gpu3d/gpu3d_edge.sv gpu3d/gpu3d_front.sv gpu3d/gpu3d_fpass.sv gpu3d/gpu3d_raster.sv \
           gpu3d/gpu3d_gxu_pkg.sv gpu3d/gpu3d_gxrom.sv gpu3d/gpu3d_gxrom_us.sv gpu3d/gpu3d_gxrom_ul.sv gpu3d/gpu3d_gxrom_uv.sv gpu3d/gpu3d_gxrom_uw.sv gpu3d/gpu3d_gxrom_uf.sv gpu3d/gpu3d_gxrom_up1.sv gpu3d/gpu3d_gxrom_up2.sv gpu3d/gpu3d_gxrom_up3.sv gpu3d/gpu3d_gxrom_up3m.sv gpu3d/gpu3d_gxrom_up3mc.sv gpu3d/gpu3d_gxlight.sv gpu3d/gpu3d_gxvfin.sv gpu3d/gpu3d_gxdiv.sv gpu3d/gpu3d_gxfront.sv gpu3d/gpu3d_gxeng.sv gpu3d/gpu3d_gxsort.sv gpu3d/gpu3d_geom.sv ds/nds_blk_arb.sv ds/nds_g3d_plane.sv ds/nds_l3d_xscroll.sv ds/nds_fr_arb.sv ds/nds_mr_arb.sv ds/nds_g3d_store.sv ds/nds_g3d_ring.sv ds/nds_gpu3d.sv \
           ds/nds_cart.sv ds/nds_spi.sv ds/nds_rtc.sv ds/nds_rtc_fw.sv ds/nds_wifi.sv ds/nds_wifi_mc.sv ds/nds_top.sv; do
    echo "set_global_assignment -name SYSTEMVERILOG_FILE \"$root/rtl/$f\""
  done
  # SERV (rtl/serv, ISC): nds_cart_scpu's processor (core_top_ds SHELL_CPU)
  for f in serv_aligner serv_alu serv_bufreg2 serv_bufreg serv_compdec serv_csr serv_ctrl serv_debug serv_decode serv_immdec \
           serv_mem_if serv_rf_if serv_rf_ram_if serv_rf_ram serv_rf_top serv_state serv_top; do
    echo "set_global_assignment -name VERILOG_FILE \"$root/rtl/serv/$f.v\""
  done
  echo "set_global_assignment -name SEARCH_PATH \"$root/rtl/pocket\""     # nds_settings.svh
  for f in nds_sig.sv nds_cdc.sv nds_pll_ds.sv nds_sdram_mc.sv nds_sdram_bus.sv nds_apf_host.sv nds_save_read.sv nds_cart_cache.sv nds_cart_scpu.sv nds_bport_share.sv nds_bus_tests.sv \
           nds_log.sv psx_pocket_pad_combo.sv nds_controls.sv nds_x2b.sv nds_psram.sv nds_psb.sv nds_video.sv nds_audio_interp.sv nds_sram.sv core_top_ds.sv; do
    echo "set_global_assignment -name SYSTEMVERILOG_FILE \"$root/rtl/pocket/$f\""
  done
  # PSRAM read data and WAIT in the input registers, as PocketQuake and openfpga-PlayStation's PSRAM probes
  for c in cram0 cram1; do
    for i in $(seq 0 15); do echo "set_instance_assignment -name FAST_INPUT_REGISTER ON -to ${c}_dq[$i]"; done
    echo "set_instance_assignment -name FAST_INPUT_REGISTER ON -to ${c}_wait"
    # outputs from IOE registers too: with the chip nearly full, the routes from
    # core registers to these pins missed the PSRAM output setup (nds-fit #62)
    for p in "a[*]" "dq[*]" adv_n cre ce0_n ce1_n oe_n we_n ub_n lb_n; do
      echo "set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to ${c}_$p"
      echo "set_instance_assignment -name FAST_OUTPUT_ENABLE_REGISTER ON -to ${c}_$p"
    done
  done
  # async SRAM (rtl/pocket/nds_sram.sv): every pin in its I/O cell register
  for p in "a[*]" "dq[*]" oe_n we_n ub_n lb_n; do
    echo "set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to sram_$p"
  done
  echo "set_instance_assignment -name FAST_OUTPUT_ENABLE_REGISTER ON -to sram_dq[*]"
  for i in $(seq 0 15); do echo "set_instance_assignment -name FAST_INPUT_REGISTER ON -to sram_dq[$i]"; done
  # SDRAM (rtl/pocket/nds_sdram_mc.sv, timed by rtl/pocket/nds_sdram_io.sdc; docs/sdram-io.md): Pocket board
  # timing, not DS behaviour. Command pins from I/O cell registers (#1643: decoded in the core, -2.97 ns setup),
  # the DQ output enable from its I/O cell register (#1643: dq[10] -0.11 ns), and D1=24 on the DQ inputs (the
  # input buffer -> capture register delay; #1643: next-beat hold -0.205 ns; openfpga-PlayStation's released setting)
  for p in ras_n cas_n we_n "a[*]" "ba[*]" "dqm[*]" "dq[*]"; do
    echo "set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to dram_$p"
  done
  echo "set_instance_assignment -name FAST_OUTPUT_ENABLE_REGISTER ON -to dram_dq[*]"
  for i in $(seq 0 15); do
    echo "set_instance_assignment -name FAST_INPUT_REGISTER ON -to dram_dq[$i]"
    echo "set_instance_assignment -name D1_DELAY 24 -to dram_dq[$i]"
  done
  # (fit branch rc10-kconst-ll, from rc8p3e-b; Standard Edition, replacing the card's I-tag and q_w location pins)
  # the ARM9 fetch answer's cone in one floating, non-reserved LogicLock region: the I-cache
  # tag and data RAMs, the instruction queue's registers and the Thumb expander, so the fitter keeps them together
  # and may still pack other logic there (#2285: I-tag -> way -> Thumb -> q_w, -1.074 ns, +1.45 ns in the block)
  r=fetchq; c="core_top:ic|nds_top:ds|cpu_domain:u_cpud|arm_cpu:g_one.u_cpu"
  echo "set_global_assignment -name LL_ENABLED ON -section_id $r"
  echo "set_global_assignment -name LL_AUTO_SIZE ON -section_id $r"
  echo "set_global_assignment -name LL_STATE FLOATING -section_id $r"
  echo "set_global_assignment -name LL_RESERVED OFF -section_id $r"
  echo "set_global_assignment -name LL_CORE_ONLY OFF -section_id $r"
  echo "set_global_assignment -name LL_SECURITY_ROUTING_INTERFACE OFF -section_id $r"
  echo "set_global_assignment -name LL_IGNORE_IO_BANK_SECURITY_CONSTRAINT OFF -section_id $r"
  echo "set_global_assignment -name LL_PR_REGION OFF -section_id $r"
  echo "set_global_assignment -name LL_ROUTING_REGION_EXPANSION_SIZE 2147483647 -section_id $r"
  # Match the inferred cells below each RAM wrapper. The I-cache ways are
  # iway[].g_hint.u_i or iway[].g_data.u_i, and the tags have a local wrapper.
  m9="$c|arm9_mem:u_mem9"
  for m in "$m9|*u_itag*|*" "$m9|arm9_ram:iway*.u_i|*" \
           "$m9|sel*" "$m9|i_rdata*" "$m9|i_rhw*" \
           "$c|arm9_core:g_a9c.u_core9|arm_thumb:u_thumb" "$c|arm9_core:g_a9c.u_core9|q_w*" "$c|arm9_core:g_a9c.u_core9|q_cls*" \
           "$c|arm9_core:g_a9c.u_core9|q_hw*" "$c|arm9_core:g_a9c.u_core9|q_kind*" "$c|arm9_core:g_a9c.u_core9|q_pa*" \
           "$c|arm9_core:g_a9c.u_core9|q_th*"; do
    echo "set_instance_assignment -name LL_MEMBER_OF $r -to \"$m\" -section_id $r"
  done
} > $top.qsf

cat > ds.sdc <<'SDC'
source "APF_DIR/apf_constraints.sdc"
# Core PLL (rtl/pocket/nds_pll_ds.sv): 0 bus, 1 mem, 2 PSRAM chip clock, 3 video, 4 video 90 degrees, 5 sys, 6 cpu (CPU_FAST), 7 2 x sys
set pll {ic|core_pll|pll|general}
set clk_bus  "${pll}\[0\].gpll~PLL_OUTPUT_COUNTER|divclk"
set clk_mem  "${pll}\[1\].gpll~PLL_OUTPUT_COUNTER|divclk"
set clk_cram "${pll}\[2\].gpll~PLL_OUTPUT_COUNTER|divclk"
set clk_vid  "${pll}\[3\].gpll~PLL_OUTPUT_COUNTER|divclk"
set clk_vid90 "${pll}\[4\].gpll~PLL_OUTPUT_COUNTER|divclk"
set clk_sys  "${pll}\[5\].gpll~PLL_OUTPUT_COUNTER|divclk"
set clk_cpu  "${pll}\[6\].gpll~PLL_OUTPUT_COUNTER|divclk"
set clk_2x   "${pll}\[7\].gpll~PLL_OUTPUT_COUNTER|divclk"
set clk_sys_e "${pll}\[8\].gpll~PLL_OUTPUT_COUNTER|divclk"   ;# clk_sys 1,554 ps early: the ARM9 I-tag fetch port (A9_ITCLK)
# PSRAM pins: PocketQuake's constraints (core_constraints.sdc) on the gated
# chip clock, as openfpga-PlayStation's hardware-run PSRAM stress probes used them.
foreach c {cram0 cram1} n {chip0 chip1} {
  create_generated_clock -name ${c}_clk_out -source [get_pins $clk_cram] [get_ports ${c}_clk]
  set outs [get_ports "${c}_a\[*\] ${c}_dq\[*\] ${c}_adv_n ${c}_cre ${c}_ce0_n ${c}_ce1_n ${c}_oe_n ${c}_we_n ${c}_ub_n ${c}_lb_n"]
  set_output_delay -clock ${c}_clk_out -max 3.0 -add_delay $outs
  set_output_delay -clock ${c}_clk_out -min -0.5 -add_delay $outs
  set_input_delay -clock ${c}_clk_out -max 6.5 -add_delay [get_ports "${c}_dq\[*\] ${c}_wait"]
  set_input_delay -clock ${c}_clk_out -min 1.0 -add_delay [get_ports "${c}_dq\[*\] ${c}_wait"]
  set caps [get_registers "*|psram|${n}|cram_dq_r\[*\] *|psram|${n}|cram_wait_r"]
  set_multicycle_path -setup 3 -from [get_clocks ${c}_clk_out] -to $caps
  set_multicycle_path -hold 2 -from [get_clocks ${c}_clk_out] -to $caps
}
# sound (rtl/sound): the engine runs on every clk_sys cycle (ce = 1 since
# 2026-10-28), so its paths keep one cycle; the two-cycle multicycle that
# ce = tick allowed (#483) is gone. Its RAMs' clock arrives later than the
# flops' (#644: -0.004 ns hold, w7[15] -> sound_run_ram datain); the plain hold
# check covers that (#1365: +0.01 ns; the 0.1 ns margin once asked for here
# reported -0.09 ns on the full chip).
# async SRAM: nds_sram holds every address two clk_sys cycles (29.8 ns) and
# drives and samples the pins from I/O cell registers, so the pin paths are
# fixed by the protocol, not by placement
set_false_path -to [get_ports "sram_a\[*\] sram_dq\[*\] sram_oe_n sram_we_n sram_ub_n sram_lb_n"]
set_false_path -from [get_ports "sram_dq\[*\]"]
# The audio interpolator (rtl/pocket/nds_audio_interp.sv) loads p_l/p_r from the mixer's out_l/out_r only
# with in_pre (sound out_pre: st == S_OUT && cnt == 0); out_l/out_r change only at cnt == 1 / 2 (rtl/sound/
# sound.sv), so p_l/p_r never capture at an edge where their source changes. Quartus packs p_l/p_r into the
# DSP's AY input registers, whose clock arrives ~0.52 ns after the LAB flops', and duplicates out_l next to
# the DSP: a 0.44 ns path the router could not pad (#2037 1asR fast corner: dac_l[4]~_Duplicate_1 ->
# p_l[10] -0.082 ns hold). -hold 1 checks hold against the edge before, which that enable makes safe
# (nds_audio_interp's simulation check: in_l never changes the clock after an in_pre load).
set ai_src [get_registers "*|sound:g_snd.u_snd|out_l\[*\]* *|sound:g_snd.u_snd|out_r\[*\]* *|sound:g_snd.u_snd|dac_l\[*\]* *|sound:g_snd.u_snd|dac_r\[*\]*"]
set ai_dst [get_registers "*|nds_audio_interp:audio_interp|p_l\[*\] *|nds_audio_interp:audio_interp|p_r\[*\]"]
set_multicycle_path -hold 1 -from $ai_src -to $ai_dst
# nds_psram (rtl/pocket/nds_psram.sv): main RAM's held request fields
# (b_word/b_wdata/b_be, clk_sys) are read on clk_mem only in the sequencer's
# WR/RD state, after the IDLE edge that sees req_valid, raised on the first
# clk_mem edge after the request toggle that changed them: three clk_mem
# edges (two kept, as for nds_psram_port before). Its read
# data (got0/got1, clk_mem, final before the done toggle; read
# through rsp_raw, held until the next read, which cannot start before the
# hand-out ends) is read on clk_sys from the edge after the one that sees
# the toggle: two clk_sys edges.
# Hold: no destination takes these values before that second edge (the
# sequencer only in WR/RD, s_rdata only while out_n counts), so a new
# value arriving at the coincident edge (#360/#361: -0.004/-0.014 ns hold
# there) changes nothing: -hold 2 checks hold against the edge before it.
set pp {*|nds_psram:psram}
set preq [get_registers "$pp|b_word\[*\] $pp|b_wdata\[*\] $pp|b_be\[*\]"]
set_multicycle_path -setup 2 -from $preq -to [get_clocks $clk_mem]
set_multicycle_path -hold 2 -from $preq -to [get_clocks $clk_mem]
# (B8: the read data is the g_raw8 MLABs, written on clk_mem and read
# without a clock by clk_sys at out_k: the same two edges)
set prd [get_keepers "$pp|got0\[*\]\[*\] $pp|got1\[*\]\[*\] $pp|*g_raw8*"]
set_multicycle_path -setup 2 -from $prd -to [get_registers "$pp|s_rdata\[*\]"]
set_multicycle_path -hold 2 -from $prd -to [get_registers "$pp|s_rdata\[*\]"]
# (BW, core_top_ds STORE_BW: a block write's words, the bwd MLAB written on clk_sys as the client hands them
# over, are read by the chips on clk_mem only in WR, as b_wdata: from the third clk_mem edge after the toggle for
# the word written with it, many more for the others (BW_EARLY: word k is written k clk_sys after the toggle and
# read about 11 k clk_mem after it). The same two edges.)
set pbw [get_keepers -nowarn "$pp|*bwd*"]
if {[get_collection_size $pbw] > 0} {
    set_multicycle_path -setup 2 -from $pbw -to [get_clocks $clk_mem]
    set_multicycle_path -hold 2 -from $pbw -to [get_clocks $clk_mem]
}
# (PSB, the PSRAM sync-burst probe card, core_top_ds PSB: a request's clk_mem count and timeouts, m_clk_r/m_to_r on
# clk_mem, final before done_t flips and held until the next request, which cannot start before the sys side has
# copied them into s_mclk/s_to at the edge that sees the flip: the read data's two edges. Nothing without PSB.)
set ppsb [get_registers -nowarn "$pp|m_clk_r\[*\] $pp|m_to_r\[*\]"]
if {[get_collection_size $ppsb] > 0} {
    set_multicycle_path -setup 2 -from $ppsb -to [get_registers "$pp|s_mclk\[*\] $pp|s_to\[*\]"]
    set_multicycle_path -hold 2 -from $ppsb -to [get_registers "$pp|s_mclk\[*\] $pp|s_to\[*\]"]
}
# The SDRAM ports (rtl/pocket/nds_sdram_bus.sv: nds_sdram_xport, clk_sys;
# nds_sdram_bport, clk_bus): the arbiter reads a port's held request (b_*)
# only after granting it, on the third clk_mem edge after the req_t flip
# that changed it at the earliest (m_valid, the grant, nds_sdram_mc's take),
# and b_* hold until the take has come back. Setup on the second edge, hold
# against the edge before the first (nothing takes them earlier). If req_s
# sees the flip on the clk_mem edge it coincides with (a hold race there),
# the take moves to the second edge after the flip: still the setup edge.
set sp [get_registers "*|nds_sdram_xport:*|b_*"]
set_multicycle_path -setup 2 -from $sp -to [get_clocks $clk_mem]
set_multicycle_path -hold 2 -from $sp -to [get_clocks $clk_mem]
# nds_sdram_bport has no copy: its clients hold c_* from the request until
# c_ready (after the take), so the same two-edge rule goes from the clients'
# own request registers: the bridge FIFO's head (bp_bridge), and the cart cache and
# save read (its address is {sel2_b ? base 2 : base} + wp, its valid busy)
# behind nds_bport_share (bp_cache), with the share's owner select
# (#795: -0.389 ns on the drain's and cache's m_wdata -> q_wdata, single-cycle)
set bpc [get_registers "*|nds_dcfifo:wfifo|rdata\[*\] *|nds_cart_cache:cache|m_* *|nds_save_read:save_read|wp* *|nds_save_read:save_read|sel2_b *|nds_save_read:save_read|busy *|nds_bport_share:x_share|*"]
set_multicycle_path -setup 2 -from $bpc -to [get_clocks $clk_mem]
set_multicycle_path -hold 2 -from $bpc -to [get_clocks $clk_mem]
# The card ROM's read words (nds_cart_cache r_data, clk_bus) reach nds_cart
# (clk_sys: dout and its word buffer q) through nds_x2b x_cart, which passes
# them on only with take (nds_bus_phase): in the clk_sys cycle that starts
# at a clk_bus edge, so they are taken at the clk_sys edge between clk_bus
# edges. The clk_sys edge coincident with r_data's launch never loads it
# (tb_ds_pocket.sv counts a word there as an error), so the hold check
# moves to the edge before it (#519: -0.091 ns hold there). Setup stays one
# cycle, and take's own path (bt -> bs) is not relaxed.
set crd [get_registers "*|nds_cart_cache:cache|r_data\[*\] *|nds_sdram_bport:bp_cache|r_data\[*\]"]
set_multicycle_path -hold 1 -from $crd -to [get_clocks $clk_sys]
# gpu3d_raster's P12 operand copies of the span descriptor (p12_ma = ad,
# p12_mc = abase << 17: the multiply-add lanes). sd_cur changes only when the
# walker loads a span, which waits until P0-P13 hold no pixel of the last one,
# and the new span's first pixel reaches P11 eleven or more advances later. So
# nothing P12 takes from sd_cur within two cycles of a change is used (a
# simulation check in gpu3d_raster asserts it: two unchanged cycles before
# any used capture). Setup on the second edge; hold against the edge before
# the launch, as for nds_psram_port: a capture at the edge sd_cur changes is
# never used either, P0-P13 being empty then (#480: -0.076 ns setup; #491/
# #492: -0.050 ns hold with -hold 1, the skew above the copy's delay).
set r3d {*|gpu3d_raster:u_raster}
# (the M10K word g_dram.u_dram holds abase/aqs: it changes the clock after
# sd_cur does, the same rule)
# (#819: "$r3d|g_dram.u_dram|*" matched nothing, the entity prefix missing:
# q[115] -> p12_mc[2][20] -0.070 ns single-cycle)
set sdc3 [get_registers "$r3d|sd_cur.* $r3d|gpu3d_dword:g_dram.u_dram|*"]
set p12c [get_registers "$r3d|p12_ma\[*\] $r3d|p12_mc\[*\]"]
set_multicycle_path -setup 2 -from $sdc3 -to $p12c
set_multicycle_path -hold 2 -from $sdc3 -to $p12c
# sd_cur takes sd_nx only when the walker loads a span (nx_full set), and
# sd_nx is written only while nx_full is clear (gpu3d_front: fe_wr needs
# !nx_full): at an edge where sd_cur captures, sd_nx does not change, so the
# new sd_nx of a write edge never meets a capture and the hold check has
# nothing to protect. Setup stays single-cycle (#519 -0.05 ns, #551 -0.027 ns
# hold at the fast corner, the copy's delay under the skew).
set_false_path -hold -from [get_registers "$r3d|sd_nx.*"] -to $sdc3
# p12_ma/p12_mc load straight from sd_nx at a span load (raster C15, 2026-10-29), the same edge as sd_cur: no hold to protect
set_false_path -hold -from [get_registers "$r3d|sd_nx.*"] -to $p12c
# nds_video's outputs (rgb/de/hs/vs, clk_sys) to core_top_ds's o_* (clk_vid
# = clk_sys / 4, same PLL): nds_video changes them only on the clk_sys edge
# two clocks after a clk_vid edge (vid_t; tb_ds_pocket fails a run whose
# outputs change less than two clk_sys clocks before a clk_vid edge), so o_*
# take each value two clk_sys periods after it is launched, and the next
# change comes two periods after that capture. Setup: two clk_sys periods;
# hold: against the clk_vid edge one clk_sys period before the launch (the
# real margin is two). #578: -0.573 ns hold on rgb[4] -> o_rgb[4] at the
# coincident edge, which the free-running phase before this allowed.
set vout [get_registers "*|nds_video:video|rgb\[*\] *|nds_video:video|de *|nds_video:video|hs *|nds_video:video|vs"]
set vin [get_registers "*|o_rgb\[*\] *|o_de *|o_hs *|o_vs"]
set_max_delay -from $vout -to $vin 29.8
set_min_delay -from $vout -to $vin -14.9
# clk_cpu (CPU_FAST: the CPUs, rtl/arm/cpu_domain.sv) comes from the same PLL,
# so Quartus relates it to clk_sys. Every crossing goes through cpu_domain's
# cdc_req (held payloads, sampled at least two receiver clocks after a
# synchronised toggle), cdc_fifo (Gray pointers) or two-flop synchronisers,
# none of which relies on the edge relationship. Each direction is bounded by
# 11 ns, under one source period (clk_cpu 11.19 ns, clk_sys 14.92 ns: the Gray
# pointers' skew bound), and hold is not required (-5 ns). Not a clock group:
# set_clock_groups would override these bounds.
# (Only with CPU_FAST: otherwise nothing uses the counter and the clock is absent.)
# clk_sys_e (A9_ITCLK): the ARM9 I-tag RAM's fetch-port address register on clk_sys 1,554 ps early. Its read is used at
# the clk_sys edge after next (16.0 ns), not the next one 1.6 ns later (#3457 / #3458: -15.27 ns): setup multicycle 2.
# Hold stays on the next clk_sys edge (1.6 ns after the launch): the new word must not reach it, which it must not.
if {[get_collection_size [get_clocks -nowarn $clk_sys_e]] > 0} {
  set_multicycle_path -setup 2 -from [get_clocks $clk_sys_e] -to [get_clocks $clk_sys]
}
if {[get_collection_size [get_clocks -nowarn $clk_cpu]] > 0} {
  set_max_delay -from [get_clocks $clk_sys] -to [get_clocks $clk_cpu] 11.0
  set_max_delay -from [get_clocks $clk_cpu] -to [get_clocks $clk_sys] 11.0
  set_min_delay -from [get_clocks $clk_sys] -to [get_clocks $clk_cpu] -5.0
  set_min_delay -from [get_clocks $clk_cpu] -to [get_clocks $clk_sys] -5.0
}
# clk_2x = 2 x clk_sys, phase 0 (the double-pumped RAMs, docs/phase2-integration.md "Double-pumped RAMs";
# nds_lcache PUMP): what clk_sys logic launches for a pumped block is taken at the coincident clk_2x edge
# a whole clk_sys cycle later (port B's write registers, enabled only there, and the check's read
# address); the block's results go back through a clk_2x register (clk_2x -> clk_sys, half a cycle,
# timed as is). The one path that is really half a cycle, the clk_sys toggle into the phase register
# (tg -> ph), is one LUT, so the relaxed check keeps it well inside it (as arm_regfile PUMP, #788).
set_multicycle_path -setup -end 2 -from [get_clocks $clk_sys] -to [get_clocks $clk_2x]
set_multicycle_path -hold -end 1 -from [get_clocks $clk_sys] -to [get_clocks $clk_2x]
# GX RF B alone holds the nominal read output through the intervening
# write. Those B-to-system paths get a full operand cycle. The buffered
# write and the phase toggle must meet the next 2x edge.
set gx_rf_phase [get_registers -nowarn {*|gpu3d_gxrf:g_rf_pump.u_rf|phase_q*}]
# GX_RF_W2: port A pumped too: its second write's registers (we2_q, wa2_q, wd2_q) launch the middle-edge write as
# port B's do, and port A's read output holds through it as port B's does
set gx_rf_mid [get_registers -nowarn {*|gpu3d_gxrf:g_rf_pump.u_rf|sys_phase* *|gpu3d_gxrf:g_rf_pump.u_rf|wa_q* *|gpu3d_gxrf:g_rf_pump.u_rf|wd_q* *|gpu3d_gxrf:g_rf_pump.u_rf|we_q* *|gpu3d_gxrf:g_rf_pump.u_rf|wa2_q* *|gpu3d_gxrf:g_rf_pump.u_rf|wd2_q* *|gpu3d_gxrf:g_rf_pump.u_rf|we2_q*}]
set gx_rf_b [get_registers -nowarn {*|gpu3d_gxrf:g_rf_pump.u_rf|*~portb_*}]
set gx_rf_a2 [get_registers -nowarn {*|gpu3d_gxrf:g_rf_pump.u_rf|*~porta_*}]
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
  set gx_rf_w2 [get_registers -nowarn {*|gpu3d_gxrf:g_rf_pump.u_rf|we2_q* *|gpu3d_gxrf:g_rf_pump.u_rf|wa2_q*}]
  if {[get_collection_size $gx_rf_w2] != 0 && [get_collection_size $gx_rf_a2] != 0} {
    set_multicycle_path -setup -start 2 -from $gx_rf_a2 -to [get_clocks $clk_sys]
    set_multicycle_path -hold -start 1 -from $gx_rf_a2 -to [get_clocks $clk_sys]
  }
  post_message -type info "GX RF second write: [get_collection_size $gx_rf_w2] registers, port A launch [get_collection_size $gx_rf_a2]"
}
# x_vwr (core_top_ds: the clk_sys -> clk_mem write chain FIFO, nds_dcfifo):
# its Gray pointers cross between clk_sys and clk_mem, which are timed as one
# group, so STA held wgray -> s_w2r's first flop to the nearest 2:3 edge pair
# (~5 ns; #901 -0.034 ns on wgray[4]). A Gray crossing needs its bits' delays
# within one period of either clock, not an edge relationship: bounded at
# 9.0 ns (under clk_mem's 9.95), hold not required (-5 ns), as clk_cpu above.
set vwr {*|nds_dcfifo:x_vwr}
set_max_delay -from [get_registers "$vwr|wgray\[*\]"] -to [get_registers "$vwr|nds_sync:s_w2r|s0\[*\]"] 9.0
set_min_delay -from [get_registers "$vwr|wgray\[*\]"] -to [get_registers "$vwr|nds_sync:s_w2r|s0\[*\]"] -5.0
set_max_delay -from [get_registers "$vwr|rgray\[*\]"] -to [get_registers "$vwr|nds_sync:s_r2w|s0\[*\]"] 9.0
set_min_delay -from [get_registers "$vwr|rgray\[*\]"] -to [get_registers "$vwr|nds_sync:s_r2w|s0\[*\]"] -5.0
set_max_delay -from [get_registers "$vwr|pgray\[*\]"] -to [get_registers "$vwr|nds_sync:s_p2w|s0\[*\]"] 9.0
set_min_delay -from [get_registers "$vwr|pgray\[*\]"] -to [get_registers "$vwr|nds_sync:s_p2w|s0\[*\]"] -5.0
# nds_psram's STREAM word count (a Gray pointer, clk_mem -> clk_sys) and the bridge port's take toggle (one bit into
# two flops, clk_mem -> clk_bus; #1403 -0.358 ns, #1404 -0.048 ns): the same bound
set_max_delay -from [get_registers "$pp|wc_g\[*\]"] -to [get_registers "$pp|wc_s1\[*\]"] 9.0
set_min_delay -from [get_registers "$pp|wc_g\[*\]"] -to [get_registers "$pp|wc_s1\[*\]"] -5.0
set brp {*|nds_sdram_bport:bp_bridge}
set_max_delay -from [get_registers "$brp|take_t"] -to [get_registers "$brp|take_s0"] 9.0
set_min_delay -from [get_registers "$brp|take_t"] -to [get_registers "$brp|take_s0"] -5.0
derive_clock_uncertainty
# Clock domains (docs/phase2-integration.md, "Clocks"): sys, bus, mem, the
# PSRAM chip clock and the video clock come from one PLL with aligned edges
# and are timed as one group (the DS core crosses to the memory clients and
# the video output synchronously); clk_74a crosses through nds_cdc (two-flop
# toggles over held bundles, a Gray-pointer FIFO).
set_clock_groups -asynchronous \
  -group { bridge_spiclk } \
  -group { clk_74a } \
  -group { clk_74b } \
  -group [get_clocks -nowarn "$clk_bus $clk_mem $clk_cram $clk_sys $clk_2x $clk_sys_e $clk_vid $clk_vid90 cram0_clk_out cram1_clk_out"] \
  -group [get_clocks {*audio_pll*}]
# arm7_ds: one ARM7 cycle is two clocks. E's registers change only at the end of ph 1, and every register below
# captures at the end of ph 1, two clocks after them. Not here: sho/shc, opc, the read and write numbers (ph 0),
# cpsr[11] (lands in ph 0), and what comes through the register file's read, whose ph 1 number changes in ph 0 (not in the list of launches).
set a7 "*g_a7ds.u_a7|"
set a7_from {}
foreach r {ins[*] k[*] tk[*] tpcal es[*] es.* e_mem e_blk e_mul e_mull e_swp e_sr e_rs0 b_usr first mc rl[*] br[*] wcnt[*] cpsr[12] cpsr[10] cpsr[9] cpsr[8] cpsr[7] cpsr[6] cpsr[5] cpsr[4] cpsr[3] cpsr[2] cpsr[1] cpsr[0]} {
  lappend a7_from "$a7$r" "$a7$r~*"
}
set a7_to {}
foreach r {rf_wd[*] pc_f[*] addr[*] cpsr[*] es[*] es.* rl[*] br[*] wcnt[*] first mc z_en z_lo x e_v d_v} {
  lappend a7_to "$a7$r" "$a7$r~*"
}
set a7_fr [get_registers -nowarn $a7_from]
lappend a7_to "${a7}altdpram:rf_rtl_0|*"
set a7_tr [get_registers -nowarn $a7_to]
if {[get_collection_size $a7_fr] > 0} {
  set_multicycle_path -setup 2 -from $a7_fr -to $a7_tr
  set_multicycle_path -hold 1 -from $a7_fr -to $a7_tr
  post_message -type info "arm7_ds 2-clock paths: [get_collection_size $a7_fr] -> [get_collection_size $a7_tr]"
}
# The fabric's request: addr, be, wdata load on entering S_GO. An I/O register captures on S_GO's second clock (io_go2), the
# VRAM on S_WAIT: 2 clocks. A 2D fill's ack (nds_vram g_ack) needs g_req, which takes g_off out of the resolver: no path from addr.
# The cart's read register (nds_cart io_rdata) captures under rd = io_req (nds_io cart_req), S_GO's second clock, as the
# other I/O (RC11 #2443/#2444/#2436: fabric addr -> cart_reg -> io_rdata, cone -23 / -28 / -11 ns TNS at all three fits).
# The display's parameter RAM (nds_disp u_pr): its CPU writes (pr_io, ar_we) are all under wr = io_req && io_we, S_GO's
# second clock; its other writes (clears, the pending half pw_v) and its read address take nothing from the fabric
# (RC11 #2449 1asR: fabric addr -> u_pr porta we / datain -1.90 ns; nds_sdp_ram cone -25 ns TNS).
set fab "*|nds_fabric:u_fab|"
set fab_fr [get_registers -nowarn [list "${fab}addr\[*\]" "${fab}addr\[*\]~*" "${fab}be\[*\]" "${fab}be\[*\]~*" "${fab}wdata\[*\]" "${fab}wdata\[*\]~*" "${fab}we" "${fab}we~*" "${fab}cpu" "${fab}cpu~*"]]
set fab_to {}
foreach u {nds_vram:u_vram|res_q* nds_vram:u_vram|va* nds_vram:u_vram|vwe* nds_vram:u_vram|vblk* nds_vram:u_vram|vbe* nds_vram:u_vram|vwd* nds_vram:u_vram|st* nds_vram:u_vram|vsv* nds_vram:u_vram|c_ack* nds_vram:u_vram|r_q*
           gpu2d:u_gpu2d|q_v* gpu2d:u_gpu2d|out_v* nds_cart:u_cart|io_rdata* nds_disp:u_disp|nds_sdp_ram:u_pr|* nds_io:*|* sys_*:*|* nds_sys:*|* nds_rtc*:*|* nds_spi*:*|* nds_ipc*:*|*} {
  lappend fab_to "*|$u"
}
set fab_tr [get_registers -nowarn $fab_to]
if {[get_collection_size $fab_fr] > 0 && [get_collection_size $fab_tr] > 0} {
  set_multicycle_path -setup 2 -from $fab_fr -to $fab_tr
  set_multicycle_path -hold 1 -from $fab_fr -to $fab_tr
  post_message -type info "Fabric request 2-clock paths: [get_collection_size $fab_fr] -> [get_collection_size $fab_tr]"
}
# The timers' free-running visit slot is no path to the CPU's read register (nds_sys ff_rd): ff_rd's timer word is used
# only after io_req && d_tmr (io_hit), and io_req && d_tmr implies io_tmr (sys_timers acc: io_pre on the timer address,
# checked in nds_fabric and nds_sys), which selects the RAM's address from acc_i, not slot (rel15 #2718 1asR: slot ->
# the timer RAM's address (fanout 105) -> the update -> ff_rd -0.484 ns, -0.629 at 0C). slot -> the RAM write and the
# irq / cascade registers keep their one-clock check
set tsl [get_registers -nowarn "*|sys_timers:u_tmr|slot\[*\]*"]
set tfr [get_registers -nowarn "*|nds_sys:u_sys|ff_rd\[*\]*"]
if {[get_collection_size $tsl] > 0 && [get_collection_size $tfr] > 0} {
  set_false_path -from $tsl -to $tfr
}
post_message -type info "Timer slot -> ff_rd false path: [get_collection_size $tsl] -> [get_collection_size $tfr]"
# Fitter-only overconstraint (RC11 T1): the three ARM9 cones that stay negative at card 3b (#2484 1asR / #2485 7asR):
# the I-tag -> hit -> i_rdata -> Thumb expansion -> q_w / q_cls (-0.835 / -0.614 ns), the D fill -> der -> d_sel_h ->
# d_rdata_f -> m_ldv -> e_bw / w_wd (-0.832 ns at 7asR) and w_pg -> d_ok -> stall -> m_res (#2458). quartus_fit
# places and routes them against a clk_sys period 1 ns shorter (DS_T1_NS, 0 = off); quartus_sta reads this file
# without it, so the timing receipt and its PASS/FAIL stay against the real 67 MHz relationship.
if {[info exists ::TimeQuestInfo(nameofexecutable)] && $::TimeQuestInfo(nameofexecutable) eq "quartus_fit"} {
  # #3234: the compact single-RF card meets Geometry timing. Guide only
  # the two remaining full-cycle setup cones in ARM9 and sound.
  if {$gx_phase_n != 0} {
    set rf_a9_launch [get_registers -nowarn {*|arm9_core:g_a9c.u_core9|q_hw* *|arm9_core:g_a9c.u_core9|q_w*}]
    set rf_a9_c [get_registers -nowarn {*|arm9_core:g_a9c.u_core9|oh_c*}]
    set rf_snd_launch [get_registers -nowarn {*|sound:g_snd.u_snd|capcnt0* *|sound:g_snd.u_snd|capcnt1*}]
    set rf_snd_reg [get_registers -nowarn {*|sound:g_snd.u_snd|st.S_REG*}]
    set n_a9_from [get_collection_size $rf_a9_launch]
    set n_a9_to [get_collection_size $rf_a9_c]
    set n_snd_from [get_collection_size $rf_snd_launch]
    set n_snd_to [get_collection_size $rf_snd_reg]
    # SOUND=0 dev cards build no sound unit at all: its half of the guide is skipped only then (no register of
    # g_snd.u_snd exists); with the unit present a renamed or pruned cone still stops the fit
    set snd_built [expr {[get_collection_size [get_registers -nowarn {*|sound:g_snd.u_snd|*}]] > 0}]
    if {$n_a9_from < 10 || $n_a9_to < 3 || ($snd_built && ($n_snd_from < 4 || $n_snd_to < 1))} {
      error "GX RF chip tail paths: ARM9 $n_a9_from/$n_a9_to, sound $n_snd_from/$n_snd_to"
    }
    set rf_tail_max [expr {[get_clock_info -period [get_clocks $clk_sys]] - 0.45}]
    set_max_delay -from $rf_a9_launch -to $rf_a9_c $rf_tail_max
    if {$snd_built} {
      set_max_delay -from $rf_snd_launch -to $rf_snd_reg $rf_tail_max
    }
    post_message -type info "GX RF chip fitter paths: ARM9 $n_a9_from/$n_a9_to, sound $n_snd_from/$n_snd_to at $rf_tail_max ns"
  }
  set t1_ns DS_T1_NS
  if {$t1_ns > 0} {
    set a9 "*|arm9_core:g_a9c.u_core9|"
    set m9 "*|arm9_mem:u_mem9|"
    # card 3e (#2493 1asR / #2494 7asR): operand B -> shifter -> address adder -> w_pg / w_addr, operand B -> Z ->
    # cpsr_s, the D hit -> d_ok -> e_live -> cpsr_s, the condition -> redirect -> i_addr_r -> f_tm, operand B -> m_wd;
    # card 3f (#2496 7asR): operand B -> address adder -> the ITCM / DTCM port B address and w_ra
    # RC12c-full #2571 1asR: w_pg -> region match -> d_ok -> stall -> e_live -> mq_acch -0.178 (routes across the chip)
    set t1_to [get_registers -nowarn [list "${a9}q_w\[*" "${a9}q_cls\[*" "${a9}e_bw\[*" "${a9}w_wd\[*" "${a9}m_res\[*" \
      "${a9}cpsr_s\[*" "${a9}m_wd\[*" "${a9}m_da\[*" "${m9}w_pg\[*" "${m9}w_addr\[*" "${m9}f_tm" "${m9}f_tm~*" \
      "${m9}w_ra\[*" "${m9}arm9_ram:u_itcm|*~portb_address_reg*" "${m9}arm9_ram:u_dtcm|*~portb_address_reg*" \
      "${a9}mq_acch\[*" "${a9}q_hpc\[*" "${a9}q_kind\[*" "${a9}q_hw\[*" "*|gpu2d_bg:u_bg|s4.kb\[*"]]
    # RC12f #2580 1asR: w_pg -> region match -> stall -> pop -> the queue's load enable -> q_hpc / q_kind (-0.272,
    # -0.161; q_hw +0.191 on the same enable) and gpu2d_bg s3_lb.done -> s4.kb (-0.043)
    if {[get_collection_size $t1_to] > 0} {
      set t1_max [expr {[get_clock_info -period [get_clocks $clk_sys]] - $t1_ns}]
      set_max_delay -from [get_clocks $clk_sys] -to $t1_to $t1_max
      post_message -type info "T1 fitter overconstraint: [get_collection_size $t1_to] registers at $t1_max ns"
    }
    # T2: the I-tag -> way hit -> i_rhw -> Thumb expansion -> q_w / q_cls cone gets a further 0.5 ns (RC12f #2581
    # 7asR -0.525 at 0C with T1 on: four routes of 1.0-1.2 ns between the tag RAM, the hit mux and u_thumb)
    set t2_to [get_registers -nowarn [list "${a9}q_w\[*" "${a9}q_cls\[*"]]
    if {[get_collection_size $t2_to] > 0} {
      set t2_max [expr {[get_clock_info -period [get_clocks $clk_sys]] - $t1_ns - 0.5}]
      set_max_delay -from [get_clocks $clk_sys] -to $t2_to $t2_max
      post_message -type info "T2 fitter overconstraint: [get_collection_size $t2_to] fetch-queue registers at $t2_max ns"
    }
  }
  # H1: a hold margin for the fitter on the 3D caches' pump writes (bwd -> the M10K's port B data-in register, on
  # the pump clock): RC12c-full #2572 1asR -0.047 / #2573 7asR -0.025 ns at the fast 0C corner (#2570 +0.011, #2571
  # +0.053 before). The RAM's clock tap is later than the flop's; asking the router for 0.2 ns makes it pad the hop.
  # quartus_sta keeps the plain hold check (receipt unchanged)
  set h1_fr [get_registers -nowarn [list \
      "*|nds_g3d_cache2:*|*g_pump.g_w*bwd*" \
      "*|nds_g3d_cache2:*|*g_pump.g_pack2.write_data*"]]
  set h1_to [get_registers -nowarn [list \
      "*|nds_g3d_cache2:*|gpu3d_tdp2c:g_pump.g_w*|*~portb_datain_reg*" \
      "*|nds_g3d_cache2:*|gpu3d_tdp2c_be2:g_pump.g_pack2.u_m|*~portb_datain_reg*"]]
  if {[get_collection_size $h1_fr] > 0 && [get_collection_size $h1_to] > 0} {
    set_min_delay -from $h1_fr -to $h1_to 0.2
  }
  post_message -type info "H1 fitter hold margin: [get_collection_size $h1_fr] -> [get_collection_size $h1_to] 3D pump registers at 0.2 ns"
  # H1b: the hop before it, the cache's write data (f_w, clk_sys) -> bwd (pump clock): RC12f #2581 7asR -0.018 at
  # the fast 0C corner, 2 endpoints
  if {[get_collection_size $h1_fr] > 0} {
    set_min_delay -from [get_clocks $clk_sys] -to $h1_fr 0.2
  }
  post_message -type info "H1b fitter hold margin: clk_sys -> [get_collection_size $h1_fr] pump write registers at 0.2 ns"
  # H2: the sound unit's write data w6 -> its run RAM's port A data-in register (RC12f 2690c7b75 #2590 1asR
  # u_snd|w6[27] -> sound_run_ram u_run ~porta_datain_reg33 hold -0.004 at the fast 0C corner, the one failing path)
  set h2_fr [get_registers -nowarn "*|sound:g_snd.u_snd|w6\[*"]
  set h2_to [get_registers -nowarn "*|sound:g_snd.u_snd|sound_run_ram:u_run|*~porta_datain_reg*"]
  if {[get_collection_size $h2_fr] > 0 && [get_collection_size $h2_to] > 0} {
    set_min_delay -from $h2_fr -to $h2_to 0.2
  }
  post_message -type info "H2 fitter hold margin: [get_collection_size $h2_fr] -> [get_collection_size $h2_to] sound run RAM write registers at 0.2 ns"
  # H3: the raster's next-span flag sd_nx.zlt -> its multiplier's input (Mult24) hold -0.032 ns at #3785 9asR (v45j-famt)
  set h3_fr [get_registers -nowarn "*|gpu3d_raster:u_raster|sd_nx.zlt*"]
  set h3_to [get_keepers -nowarn "*|gpu3d_raster:u_raster|Mult24*"]
  if {[get_collection_size $h3_fr] > 0 && [get_collection_size $h3_to] > 0} {
    set_min_delay -from $h3_fr -to $h3_to 0.2
  }
  post_message -type info "H3 fitter hold margin: [get_collection_size $h3_fr] -> [get_collection_size $h3_to] raster zlt -> Mult24 at 0.2 ns"
  # T5: nds_psram's request toggle, one register pair only: req_t (clk_sys) -> req_seen (clk_mem), a timed one-clk_mem
  # path between the related clocks (no synchroniser: the mem side compares req_t at once), at 4.5 ns for the fitter
  # against the 4.973 ns relation (rel15-lspill #2778 7asR -0.037 ns; the chronic crossing #639 / #1368);
  # 4.3 ns since #3414 1asR (card v10) missed by 0.071 ns at 4.5
  set t5_fr [get_registers -nowarn "*|nds_psram:psram|req_t"]
  set t5_to [get_registers -nowarn "*|nds_psram:psram|req_seen"]
  if {[get_collection_size $t5_fr] > 0 && [get_collection_size $t5_to] > 0} {
    set_max_delay -from $t5_fr -to $t5_to 4.3
  }
  post_message -type info "T5 fitter overconstraint: [get_collection_size $t5_fr] -> [get_collection_size $t5_to] psram request toggle at 4.3 ns"
  # T6: the SDRAM xports' request toggles, the same kind of pair as T5: req_t (clk_sys) -> req_s (clk_mem), sampled by
  # one flop, a timed one-clk_mem path between the related clocks; card v24 #3493 13asR missed x_sr's by 0.082 ns
  set t6_fr [get_registers -nowarn "*|nds_sdram_xport:*|req_t"]
  set t6_to [get_registers -nowarn "*|nds_sdram_xport:*|req_s"]
  if {[get_collection_size $t6_fr] > 0 && [get_collection_size $t6_to] > 0} {
    set_max_delay -from $t6_fr -to $t6_to 4.3
  }
  post_message -type info "T6 fitter overconstraint: [get_collection_size $t6_fr] -> [get_collection_size $t6_to] sdram xport request toggles at 4.3 ns"
  # #3265: the return toggle misses fast cold hold at busy and its fitter duplicate.
  # Keep the related-clock check in quartus_sta and give these endpoints routing margin.
  set psram_done [get_registers -nowarn {*|nds_psram:psram|done_t}]
  set psram_busy [get_registers -nowarn {*|nds_psram:psram|busy*}]
  if {[get_collection_size $psram_done] > 0 && [get_collection_size $psram_busy] > 0} {
    set_min_delay -from $psram_done -to $psram_busy 0.2
  }
  post_message -type info "Fitter PSRAM return hold margin: [get_collection_size $psram_done] -> [get_collection_size $psram_busy] at 0.2 ns"
  # T6: the palette cache's pump half-buffer (clk_2x) -> its read address r_a (clk_sys), a half-cycle path at 7.459 ns,
  # at 7.1 ns for the fitter (rel15f #2779 7asR -0.045 ns, 6 endpoints); point to point only
  set t6_fr [get_registers -nowarn "*|nds_g3d_cache2:g_c2.u_pc|nds_lcache:*|g_pump.hb\[*"]
  set t6_to [get_registers -nowarn "*|nds_g3d_cache2:g_c2.u_pc|r_a\[*"]
  if {[get_collection_size $t6_fr] > 0 && [get_collection_size $t6_to] > 0} {
    set_max_delay -from $t6_fr -to $t6_to 7.1
  }
  post_message -type info "T6 fitter overconstraint: [get_collection_size $t6_fr] -> [get_collection_size $t6_to] palette cache pump -> r_a at 7.1 ns"
  # H3: a hold margin on the raster's tg -> p1_ix only (rel15-ed #2758 -0.102, rel15f #2779 -0.015 ns at fast 0C)
  set h3_fr [get_registers -nowarn "*|gpu3d_raster:u_raster|tg\[*"]
  set h3_to [get_registers -nowarn "*|gpu3d_raster:u_raster|p1_ix\[*"]
  if {[get_collection_size $h3_fr] > 0 && [get_collection_size $h3_to] > 0} {
    set_min_delay -from $h3_fr -to $h3_to 0.2
  }
  post_message -type info "H3 fitter hold margin: [get_collection_size $h3_fr] -> [get_collection_size $h3_to] raster tg -> p1_ix at 0.2 ns"
  # 16e134e79, #3007: the cartridge's synchronous address crossing has one hold miss.
  set cart_fr [get_registers -nowarn "*|nds_cart:u_cart|raddr\[*"]
  set cart_to [get_registers -nowarn "*|nds_x2b:x_cart|c_addr\[*"]
  # #3384 3asR (the 055i cut card v4): the duplicated launches of bits 27, 26 and 15 miss hold by up to -0.631 ns at
  # 0.8 ns; give every bit the 1.45 ns that bit 13 already has.
  if {[get_collection_size $cart_fr] > 0 && [get_collection_size $cart_to] > 0} {
    set_min_delay -from $cart_fr -to $cart_to 1.45
  }
  post_message -type info "Fitter cart hold margin: [get_collection_size $cart_fr] -> [get_collection_size $cart_to] at 1.45 ns"
  # #3278: the duplicated bit-13 launch still reaches the cart bus too early.
  # Keep the existing bus margin and target both copies of this bit in the fitter.
  set cart_a13_fr [get_registers -nowarn {*|nds_cart:u_cart|raddr[13]*}]
  set cart_a13_to [get_registers -nowarn {*|nds_x2b:x_cart|c_addr[13]*}]
  if {[get_collection_size $cart_a13_fr] > 0 && [get_collection_size $cart_a13_to] > 0} {
    set_min_delay -from $cart_a13_fr -to $cart_a13_to 1.45
  }
  post_message -type info "Fitter cart address bit 13 hold margin: [get_collection_size $cart_a13_fr] -> [get_collection_size $cart_a13_to] at 1.45 ns"
  # #3006: P17 stalls drive the early-depth collision register.
  set ed_to [get_registers -nowarn "*|gpu3d_raster:u_raster|g_ed.ed_col*"]
  if {[get_collection_size $ed_to] > 0} {
    set ed_max [expr {[get_clock_info -period [get_clocks $clk_sys]] - 0.4}]
    set_max_delay -from [get_clocks $clk_sys] -to $ed_to $ed_max
  }
  post_message -type info "Fitter early-depth collision margin: [get_collection_size $ed_to] registers"
  # #3014 has one remaining VRAM read-line collision endpoint.
  set rb_to [get_registers -nowarn "*|nds_vram:u_vram|rb_col*"]
  if {[get_collection_size $rb_to] > 0} {
    set rb_max [expr {[get_clock_info -period [get_clocks $clk_sys]] - 0.45}]
    set_max_delay -from [get_clocks $clk_sys] -to $rb_to $rb_max
  }
  post_message -type info "Fitter VRAM collision margin: [get_collection_size $rb_to] registers"
  # #3026: timer-select through visit arithmetic to the MLAB's write data.
  # Sign-off keeps the complete same-clock path.
  set timer_fr [get_registers -nowarn "*|nds_fabric:u_fab|io_tmr*"]
  set timer_to [get_registers -nowarn "*|sys_timers:u_tmr|*~OBSERVABLEPORTADATAINREGOUT*"]
  if {[get_collection_size $timer_fr] > 0 && [get_collection_size $timer_to] > 0} {
    set timer_max [expr {[get_clock_info -period [get_clocks $clk_sys]] - 0.8}]
    set_max_delay -from $timer_fr -to $timer_to $timer_max
  }
  post_message -type info "Fitter timer visit margin: [get_collection_size $timer_fr] -> [get_collection_size $timer_to] registers"

  # #3276: the raster and SDRAM paths pass. Guide the displaced setup paths
  # by their actual launch and latch families, using the unchanged STA checks.
  set period_sys [get_clock_info -period [get_clocks $clk_sys]]
  # #3322: the registered ARM7 register-file selectors reach sho[11] late.
  # Guide that whole same-clock shifter capture family during place/route.
  set a7_src [get_registers -nowarn {*|arm7_ds:g_a7ds.u_a7|rd_q* *|arm7_ds:g_a7ds.u_a7|rs_q* *|arm7_ds:g_a7ds.u_a7|br_q* *|arm7_ds:g_a7ds.u_a7|ra_rm[*] *|arm7_ds:g_a7ds.u_a7|ra_rs[*] *|arm7_ds:g_a7ds.u_a7|ra_rd[*] *|arm7_ds:g_a7ds.u_a7|ra_br[*]}]
  set a7_dst [get_registers -nowarn {*|arm7_ds:g_a7ds.u_a7|sho[*]*}]
  if {[get_collection_size $a7_src] > 0 && [get_collection_size $a7_dst] > 0} {
    set_max_delay -from $a7_src -to $a7_dst [expr {$period_sys - 0.45}]
  }
  post_message -type info "G-B area ARM7 shifter fitter guide: [get_collection_size $a7_src] -> [get_collection_size $a7_dst] at 0.45 ns margin"
  foreach {label launch latch margin} {
    fetch  {*|arm9_itag3:g_dense_itag.u_itag|*~portb*}
           {*|arm9_core:g_a9c.u_core9|q_w*} 2.15
    issue  {*|arm9_mem:u_mem9|w_pg*}
           {*|arm9_core:g_a9c.u_core9|*pcv* *|arm9_core:g_a9c.u_core9|*spsr_m*~OBSERVABLEPORTADATAINREGOUT*} 0.65
    front  {*|gpu3d_gxfront:u_front|st_a*}
           {*|gpu3d_gxfront:u_front|busy* *|gpu3d_gxfront:u_front|st_a*} 0.90
    fifo   {*|gpu3d_gxfront:u_front|gpu3d_ram:g_spill.u_ent|*~PORT_B_WRITE_ENABLE_REG}
           {*|gpu3d_gxrom_up2d:g_romdp.g_p2.u_rom|*~porta_address_reg*} 0.65
    fabric {*|nds_fabric:u_fab|addr*}
           {*|nds_fabric:u_fab|rdata*} 0.45
    store  {*|nds_g3d_ring:g_ring.u_ringx|wdone*}
           {*|nds_g3d_store:g_ext.u_store|fst.F_*} 0.45
  } {
    set src [get_registers -nowarn $launch]
    set dst [get_registers -nowarn $latch]
    set from_n [get_collection_size $src]
    set to_n [get_collection_size $dst]
    if {$from_n > 0 && $to_n > 0} {
      set_max_delay -from $src -to $dst [expr {$period_sys - $margin}]
    }
    post_message -type info "Raster/SDRAM card fitter setup $label: $from_n -> $to_n, margin $margin ns"
  }
  set a7_tag_in [get_registers -nowarn {*|nds_arm7_port:g_a7c.u_p7|cki_a*}]
  set a7_tag_hit [get_registers -nowarn {*|nds_arm7_port:g_a7c.u_p7|nds_lcache:u_itag|g_pump.hm*}]
  if {[get_collection_size $a7_tag_in] > 0 && [get_collection_size $a7_tag_hit] > 0} {
    set_min_delay -from $a7_tag_in -to $a7_tag_hit 0.60
  }
  post_message -type info "Raster/SDRAM card fitter ARM7 I-tag hold: [get_collection_size $a7_tag_in] -> [get_collection_size $a7_tag_hit] at 0.60 ns"
  # (#3432's D-tag hold margin, ckd_a -> u_dtag hm 0.60 ns, was dropped after #3436 / #3441 / #3446: with it the fitter
  # slowed hm's inputs and the D-tag RAM -> hm setup missed at three seeds; the setup guide below stays.)
  # #3436 9asR (card v13): with the hold margins above, the D-tag's pumped RAM -> its hit match missed setup by 0.246 ns
  # (one clk_2x period, an M10K launch with ~-1.3 ns skew). Give both tags' RAM -> hm a fitter-only setup margin too.
  # (*u_dtag / *u_itag: since DPK the D-tag is g_dtp.u_dtag, and with ITD the I-tag is g_itd's queue, not an nds_lcache;
  # the plain u_dtag / u_itag names matched nothing from then on: the fit logs said "0 -> 0")
  set a7_pm_ram [get_keepers -nowarn {*|nds_arm7_port:g_a7c.u_p7|nds_lcache:*u_dtag|gpu3d_tdp2c:g_pump.u_m|* *|nds_arm7_port:g_a7c.u_p7|nds_lcache:*u_itag|gpu3d_tdp2c:g_pump.u_m|*}]
  set a7_pm_hm [get_registers -nowarn {*|nds_arm7_port:g_a7c.u_p7|nds_lcache:*u_dtag|g_pump.hm* *|nds_arm7_port:g_a7c.u_p7|nds_lcache:*u_itag|g_pump.hm*}]
  if {[get_collection_size $a7_pm_ram] > 0 && [get_collection_size $a7_pm_hm] > 0} {
    set_max_delay -from $a7_pm_ram -to $a7_pm_hm [expr {[get_clock_info -period [get_clocks $clk_2x]] - 0.40}]
  }
  post_message -type info "Card v14 fitter ARM7 tag RAM -> hm setup: [get_collection_size $a7_pm_ram] -> [get_collection_size $a7_pm_hm], margin 0.40 ns"
  # T7 (family 6, fitting.md "Release-line timing families"): the ARM7 D-tag's pumped RAM (nds_lcache g_dtp.u_dtag, the
  # generate block's name) -> arm7_ds's register file MLAB (rf_rtl_0), one clk_sys cycle: #3972 13asR -0.010 ns, #3980 13asR
  # -0.001 ns (slow 0C, 1 endpoint). A fitter-only setup margin of 0.30 ns, as the tag RAM -> hm guide above; quartus_sta
  # signs off against the plain 14.917 ns relationship
  set t7_fr [get_keepers -nowarn {*|nds_arm7_port:g_a7c.u_p7|nds_lcache:*u_dtag|gpu3d_tdp2c:g_pump.u_m|*}]
  set t7_to [get_keepers -nowarn {*|arm7_ds:g_a7ds.u_a7|altdpram:rf_rtl_0|*}]
  if {[get_collection_size $t7_fr] > 0 && [get_collection_size $t7_to] > 0} {
    set_max_delay -from $t7_fr -to $t7_to [expr {[get_clock_info -period [get_clocks $clk_sys]] - 0.30}]
  }
  post_message -type info "T7 fitter ARM7 D-tag RAM -> arm7_ds register file setup: [get_collection_size $t7_fr] -> [get_collection_size $t7_to], margin 0.30 ns"
  # #3517 1asR (card v29 + SD_RLAT): the GX register file pump's phase toggle, sys_phase (clk_sys) -> phase_q (clk_2x),
  # missed its next-2x-edge setup by 0.209 ns (one LUT; the cells were placed apart). Same fitter-only margin as the
  # ARM7 tags' pumped RAM -> hm above. #3571 13asR (card v41) missed it by 0.464 ns at that 0.40 ns margin: 0.80.
  set gx_ph_fr [get_registers -nowarn {*|gpu3d_gxrf:g_rf_pump.u_rf|sys_phase*}]
  set gx_ph_to [get_registers -nowarn {*|gpu3d_gxrf:g_rf_pump.u_rf|phase_q* *|gpu3d_gxrf:g_rf_pump.u_rf|mid_a*}]
  if {[get_collection_size $gx_ph_fr] > 0 && [get_collection_size $gx_ph_to] > 0} {
    set_max_delay -from $gx_ph_fr -to $gx_ph_to [expr {[get_clock_info -period [get_clocks $clk_2x]] - 0.80}]
  }
  post_message -type info "GX RF pump phase fitter setup: [get_collection_size $gx_ph_fr] -> [get_collection_size $gx_ph_to], margin 0.80 ns"


  # #3339 moved the hold miss to other inputs on the same P3 DSP bank.
  # Keep the bank packed and guide the whole direct P2 numerator slice.
  set r3_num [get_registers -nowarn {*|gpu3d_raster:u_raster|p2_num[*]*}]
  set r3_dsp [get_registers -nowarn {*|gpu3d_raster:u_raster|g_drec.r3_m1[*]*}]
  set r3_from_n [get_collection_size $r3_num]
  set r3_to_n [get_collection_size $r3_dsp]
  if {$r3_from_n && $r3_to_n} {
    set_min_delay -from $r3_num -to $r3_dsp 0.65
  }
  post_message -type info "Raster P3 bank fitter hold: $r3_from_n -> $r3_to_n at 0.65 ns"

  # #3346 seed 3asR: the edge slope/base snapshot to the P12 left/right
  # bounds misses same-clock hold at two fast-cold endpoints. Guide the
  # full family in the fitter; sign-off uses the original hold requirement.
  set p12_bounds_from [get_registers -nowarn {*|gpu3d_raster:u_raster|sd_nx.abase* *|gpu3d_raster:u_raster|sd_nx.ad*}]
  set p12_bounds_to [get_registers -nowarn {*|gpu3d_raster:u_raster|p12_left* *|gpu3d_raster:u_raster|p12_right*}]
  set p12_bounds_from_n [get_collection_size $p12_bounds_from]
  set p12_bounds_to_n [get_collection_size $p12_bounds_to]
  if {$p12_bounds_from_n && $p12_bounds_to_n} {
    set_min_delay -from $p12_bounds_from -to $p12_bounds_to 0.20
  }
  post_message -type info "Raster P12 bounds fitter hold: $p12_bounds_from_n -> $p12_bounds_to_n at 0.20 ns"

  # #3347 seed 3asR: the ARM9 memory state to the queue access field
  # leaves one setup endpoint. Apply extra fitter margin to this family.
  set a9_mq_state [get_registers -nowarn "*|arm9_mem:u_mem9|st\[*\]*"]
  set a9_mq_access [get_registers -nowarn "*|arm9_core:g_a9c.u_core9|mq_acc\[*\]*"]
  set a9_mq_state_n [get_collection_size $a9_mq_state]
  set a9_mq_access_n [get_collection_size $a9_mq_access]
  set a9_mq_max [expr {[get_clock_info -period [get_clocks $clk_sys]] - 0.35}]
  if {$a9_mq_state_n && $a9_mq_access_n} {
    set_max_delay -from $a9_mq_state -to $a9_mq_access $a9_mq_max
  }
  post_message -type info "ARM9 queue access fitter setup: $a9_mq_state_n -> $a9_mq_access_n at $a9_mq_max ns"

  # #3357 5asR / #3364 3asR (055i on 71cdf4e0f): CPSR to the shifter's flag select (cpsr_s -> e_shc.fasr,
  # -0.096 ns) and the DTCM mask to the Thumb BL state (dtcm_mask -> bl_v, -0.467 ns); #3356 9asR (diag055b) adds the
  # write address to the coprocessor field (w_addr -> m_cop, -0.072 ns) and the memory state loop (st -> st, -0.078 ns).
  # a9_mwd (058t3 086df487b #4002 5asR, -0.004 ns, the one failing endpoint): the operand B select oh_b -> the store data m_wd.
  # a9_qhw (fa9f72fc5 / 058t2: #3982 13asR -0.245 -> q_pa, #3985 5asR -0.464 -> rl_r, #3987 1asR -0.431 -> oh_c; #3986 9asR
  # passed): the Thumb head halfword q_hw[0] -> the block transfer's list (rl_list) and its base-writeback test fwb (a
  # variable shift of the list by rn) -> pop / the register-read select / the queue enables.
  # Fitter-only margin; sign-off unchanged. (A q_cls / mcl -> oh_b guide was dropped after #3374 3asR: with it the
  # I-tag -> q_cls fetch cone failed at -1.270 ns, q_cls being pulled out of the bound ARM9 fetch region.)
  foreach {label launch latch margin} {
    a9_fasr {*|arm9_core:g_a9c.u_core9|cpsr_s[*]*}
            {*|arm9_core:g_a9c.u_core9|e_shc.fasr*} 0.45
    a9_blv  {*|arm9_mem:u_mem9|dtcm_mask[*]*}
            {*|arm9_core:g_a9c.u_core9|bl_v*} 0.45
    a9_mcop {*|arm9_mem:u_mem9|w_addr[*]*}
            {*|arm9_core:g_a9c.u_core9|m_cop[*]*} 0.45
    a9_st   {*|arm9_mem:u_mem9|st[*]*}
            {*|arm9_mem:u_mem9|st[*]*} 0.35
    a9_mwd  {*|arm9_core:g_a9c.u_core9|oh_b[*]*}
            {*|arm9_core:g_a9c.u_core9|m_wd[*]*} 0.45
    a9_qhw  {*|arm9_core:g_a9c.u_core9|q_hw[0][*]*}
            {*|arm9_core:g_a9c.u_core9|oh_c[*]* *|arm9_core:g_a9c.u_core9|rl_r[*]* *|arm9_core:g_a9c.u_core9|q_pa[*]*} 0.45
  } {
    set src [get_registers -nowarn $launch]
    set dst [get_registers -nowarn $latch]
    set from_n [get_collection_size $src]
    set to_n [get_collection_size $dst]
    if {$from_n > 0 && $to_n > 0} {
      set_max_delay -from $src -to $dst [expr {$period_sys - $margin}]
    }
    post_message -type info "ARM9 card fitter setup $label: $from_n -> $to_n, margin $margin ns"
  }
  # #3374 3asR (the 055i cut card): the PSRAM chip sequencer's latency counter to its idle state and read-data
  # capture on clk_mem (latency_counter -> g_chip[].st_none / r_data, -0.571 ns, 8 paths). Fitter-only margin.
  set pq_lat [get_registers -nowarn {*|nds_pq_psram2:chips|latency_counter[*]*}]
  set pq_st [get_registers -nowarn {*|nds_pq_psram2:chips|g_chip[*].st_none* *|nds_pq_psram2:chips|g_chip[*].r_data*}]
  set pq_lat_n [get_collection_size $pq_lat]
  set pq_st_n [get_collection_size $pq_st]
  if {$pq_lat_n && $pq_st_n} {
    set_max_delay -from $pq_lat -to $pq_st [expr {[get_clock_info -period [get_clocks $clk_mem]] - 0.45}]
  }
  post_message -type info "PSRAM latency fitter setup: $pq_lat_n -> $pq_st_n, margin 0.45 ns"
  # #3483 9asR (card v22): the raster's linear-weight zero test, dword RAM q / dt_ix10 -> p11_lf0 (-0.060 ns): r_lf0.
  # #3495 1asR (card v24): sd_nx.alt -> p12_left (-0.015 ns): r_nxl; #3493 13asR: p21_sh -> p22_sh (-0.070 ns): r_p22.
  # #3503 1asR (card v26): sd_late2.texparam -> p21_sh missed by 0.376 ns at r_txsh's 0.45 ns margin: 0.70.
  # #3687 13asR (v44b + RHW): the raster's p17_ntex -> pp_pal_addr (-0.570 ns, 15 paths): r_p17.
  # #3785 9asR (v45j-famt): the edge unit's ho_valid -> the front's vertex-y RAM u_vys port-B address (-0.241 ns): r_vys.
  # #3780 9asR (v45i): rfm1 -> the ITCM RAM's inputs (-0.147 ns): a9_wa latches u_itcm too.
  # #3778 9asR (v45h): the ARM9 register file RAM rfm1 -> cpsr_s (-0.168 ns): a9_wa latches cpsr_s too.
  # gx_fifo / gx_pcd / gx_pf: the dev line's GX entry RAM, control store rd1 and FIFO-model guides (#3759, #3762, #3765;
  # the old 'fifo' guide matched 0 -> 0). #3777 9asR (v45g): the ARM9 cpsr_s -> mcl (-0.614 ns): a9_mcl.
  # #3845 5asR (NDSPlay057t batch 1): the ARM9 fetch PC q_hpc -> its adder -> kconst (-0.540 ns, 13 ns of routing): a9_kc.
  # #3712 13asR / #3731 5asR (NDSPlay057c): the polygon unit's pl / pi -> MS's control store rd0 address and pcq (-0.534 /
  # -0.470 ns): gx_pu. #3733 11asR: the ARM7 fetch cache's data RAM u_ic -> arm7_ds d_ins (-0.557 ns, an M10K launch): a7_ic.
  # #3740 9asR (v45e) / #3724 13asR (v45d): arm9_mem's D-tag RAM and mr_cut -> arm9_core's mq_a / mq_b (-0.122 / -0.882 ns): a9_mq.
  # #3741 3asR (v45e): sd_late2.attr -> p21_sh's alpha (-1.122 ns); r_txsh's launch was sd_late2.texparam, now the one flag
  # sd_late2_tx: r_txsh launches from sd_late2_tx, sd_late2.attr and p20_sv too (#3743 NDSDevToon: p20_sv -> p21_sh -1.582 ns).
  # #3739 13asR (v45e): the ARM9 register file's RAM rfm1 -> arm9_mem w_addr (-0.982 ns, an M10K launch): a9_wa.
  # #3965 13asR (exact pool): the GX entry RAM -> gxeng's SPLIT queue MLABs u_tq / u_wq (-0.377 ns, family 2): gx_entq.
  # (*g_rfk*.rfm*: with A9_RF M10K_BMLAB the RAMs are g_rfkb.rfm0/1/2; g_rfk.rfm* matched nothing: #3980's log "0 -> 204")
  # #3509 1asR (card v27): the fabric's write data -> the GX register write's pre-stage, wdata -> g_wpre (-0.145 ns): f_wpre.
  # #3532 13asR (card v32): the OAM RAM -> the OBJ entry's end x, e_end -> o_xend (-0.086 ns, an M10K launch): o_xend.
  # #3535 13asR (card v33): the GX spill's used count -> the light unit's count, g_spill.ul -> cnt (-0.284 ns): gx_spl.
  # #3569 9asR (card v40): the fabric's address -> the display register RAM u_pr's write enable (-0.680 ns): f_prwe.
  # #3582 9asR (card v42 no sound): the beat store's pending W2 write pw2 -> the split's job end -> its group ring's
  # read pointer pqr (-0.695 ns, 15.4 ns data): gx_pqr. #3582 / #3583: MS's control store, rd1 -> rs's address
  # #3683 1asR (v44b): the engine's accumulator acc -> R (-0.776 ns): gx_acc.
  # #3674 9asR (v44): the GX front's packer word pk_w -> the NAR RAM's data in (-0.715 ns): gx_pkw.
  # (-0.666 / -0.206 ns, M10K to M10K): p3m_rs. In the fitter a RAM port's registers are ~porta* / ~portb* (STA's
  # ~PORT_A_WRITE_ENABLE_REG matched nothing at #3592: 0 -> 18)
  # #3399 13asR (card v8): the ARM7 2-way fetch hit path, I-tag pumped RAM -> hit way (ihw) -> way select (iq) ->
  # Thumb expansion -> arm7_ds d_ins (-0.988 ns, 14 paths; an M10K launch, ~-1.24 ns skew). #3403 7asR: the light unit's
  # count/write strobe -> gxeng rf_wd -> vector lane 1's write data (-0.175 ns, 82 % routing). Fitter-only margin.
  # fu_bc (#4061 1asR, the release-deferral line): the bounds' clock counter bc -> b_fin -> the bound muxes ->
  # the 21-bit > kb comparator -> kb, -0.213 ns on 12 endpoints, all launching from bc[0]~DUPLICATE. fu_kb above
  # launches from bw and does not cover it. The path is bc == 3'd4 through b_fin's AND-OR tree into three mux
  # selects, so the comparator's operands arrive late; the margin buys the fitter the room to retime around it.
  # (No comment inside the list itself: #4062 put one there and Tcl shifted every quadruple after it.)
  # tc_sq (#4071 17asR): the texture cache's tag write buffer lw_a / la_q into the scanner's request queue read
  # address — 11 endpoints, -0.266..-0.118 ns, every one nds_lcache_n u_t -> gpu3d_lram g_qs u_q2 rdaddr. busy is
  # pend alone, so a fill's combinational address runs straight into s_go and sq; the margin lets the fitter
  # register or retime it without changing when the scanner may ask.
  # r_tag (#4068 17asR): the raster's p17_ntex -> the TXD/PXD pipeline's tag shifts. The seven endpoints are all
  # p17_ntex[0] into txd_tag / pxd_tag / tg[..][22], -0.051 ns; r_p17 above guides it to pp_pal_addr only. The
  # tag registers sit one stage past the pops with adv, so the margin lets the fitter retime around the shift.
  # (D5: the next-address fields moved: nx is in rd0 with tgt, cond / xarg in rd1, so p3m_rs / gx_pcd launch from both
  # and gx_pu latches every dictionary's address; with two dictionaries nx and cond were both in rd1. gx_dlu: #3999 1asR
  # -0.006 ns, the q0 dictionary rd0 (nx tgt wx | ma out) -> gxlight cnt. No comments inside the list below: Tcl reads
  # them as list words, which shifted every quadruple after them in #4000-#4005)
  foreach {label launch latch margin} {
    a7_ihit {*|nds_arm7_port:g_a7c.u_p7|nds_lcache:u_itag|*}
            {*|arm7_ds:g_a7ds.u_a7|d_ins[*]*} 1.00
    gx_lwd  {*|gpu3d_gxlight:g_lu.u_light|cnt[*]*}
            {*|gpu3d_gxeng:u_eng|gpu3d_lram:g_vx.g_lane[*].u_vm|*} 0.45
    g2d_mb  {*|gpu2d:u_gpu2d|wst.dispcnt[*]*}
            {*|gpu2d_bg:u_bg|s6.rgb[*]*} 0.45
    r_txsh  {*|gpu3d_raster:u_raster|sd_late2.texparam[*]* *|nds_gpu3d:g_3d.u_gpu3d|r_dispcnt[*]* *|gpu3d_raster:u_raster|sd_late2_tx* *|gpu3d_raster:u_raster|sd_late2.attr[*]* *|gpu3d_raster:u_raster|p20_sv[*]*}
            {*|gpu3d_raster:u_raster|p21_sh[*]*} 0.70
    fu_kb   {*|gpu3d_gxfu:g_fu.u_fu|bw[*]*}
            {*|gpu3d_gxfu:g_fu.u_fu|kb[*]*} 0.45
    fu_bc   {*|gpu3d_gxfu:g_fu.u_fu|bc[*]*}
            {*|gpu3d_gxfu:g_fu.u_fu|kb[*]*} 0.70
    r_lf0   {*|gpu3d_raster:u_raster|gpu3d_dword:g_dram.u_dram|* *|gpu3d_raster:u_raster|dt_ix10[*]*}
            {*|gpu3d_raster:u_raster|p11_lf0*} 0.45
    r_p17   {*|gpu3d_raster:u_raster|p17_ntex*}
            {*|gpu3d_raster:u_raster|pp_pal_addr[*]*} 0.70
    r_tag   {*|gpu3d_raster:u_raster|p17_ntex*}
            {*|gpu3d_raster:u_raster|txd_tag[*]* *|gpu3d_raster:u_raster|pxd_tag[*]* *|gpu3d_raster:u_raster|tg[*]*} 0.70
    tc_sq   {*|nds_g3d_cache2:g_c2.u_tc|nds_lcache_n:g_tsh.u_t|lw_a[*]* *|nds_g3d_cache2:g_c2.u_tc|nds_lcache_n:g_tsh.u_t|la_q[*]*}
            {*|nds_gpu3d:g_3d.u_gpu3d|nds_g3d_cache2:g_c2.u_tc|gpu3d_lram:g_qs.u_q2|*} 0.70
    r_nxl   {*|gpu3d_raster:u_raster|sd_nx.alt[*]*}
            {*|gpu3d_raster:u_raster|p12_left[*]*} 0.45
    r_p22   {*|gpu3d_raster:u_raster|p21_sh[*]*}
            {*|gpu3d_raster:u_raster|p22_sh[*]*} 0.45
    f_wpre  {*|nds_fabric:u_fab|wdata[*]*}
            {*|nds_gpu3d:g_3d.u_gpu3d|g_wpre[*]*} 0.45
    o_xend  {*|gpu2d:u_gpu2d|gpu2d_ram_be:u_oam_lo|* *|gpu2d:u_gpu2d|gpu2d_ram_be:u_oam_hi|*}
            {*|gpu2d_obj:u_obj|o_xend[*]*} 0.45
    gx_dlu  {*|gpu3d_gxrom_up3m*d:g_romdp.g_p3m*.u_rom|*rd0*~porta*}
            {*|gpu3d_gxlight:g_lu.u_light|cnt[*]*} 0.45
    gx_spl  {*|gpu3d_gxfront:u_front|g_spill.ul[*]*}
            {*|gpu3d_gxlight:g_lu.u_light|cnt[*]*} 0.45
    f_prwe  {*|nds_fabric:u_fab|addr[*]*}
            {*|nds_disp:u_disp|nds_disp_ram:u_pr|*} 0.45
    gx_lfu  {*|gpu3d_gxlight:g_lu.u_light|wn[*]* *|gpu3d_gxlight:g_lu.u_light|cnt[*]*}
            {*|gpu3d_gxfu:g_fu.u_fu|vp0[*]* *|gpu3d_gxfu:g_fu.u_fu|la[*]*} 0.45
    gx_pqr  {*|gpu3d_gxfu:g_fu.u_fu|pw*}
            {*|gpu3d_gxeng:u_eng|g_pu.pqr[*]* *|gpu3d_gxeng:u_eng|g_pu.rn[*]*} 0.70
    gx_acc  {*|gpu3d_gxeng:u_eng|acc[*]*}
            {*|gpu3d_gxeng:u_eng|R[*]*} 0.70
    gx_pkw  {*|gpu3d_gxfront:u_front|pk_w[*]*}
            {*|gpu3d_gxfront:u_front|gpu3d_ram:g_narc.u_nar|*~porta_datain_reg*} 0.70
    p3m_rs  {*|gpu3d_gxrom_up3m*d:g_romdp.g_p3m*.u_rom|*rd0*~porta* *|gpu3d_gxrom_up3m*d:g_romdp.g_p3m*.u_rom|*rd1*~porta*}
            {*|gpu3d_gxrom_up3m*d:g_romdp.g_p3m*.u_rom|*rs*~porta_address_reg*} 0.80
    r_vys   {*|gpu3d_edge:u_edge|ho_valid*}
            {*|gpu3d_front:u_front|gpu3d_ram:g_vysm.u_vys|*~portb_address_reg*} 0.70
    gx_fifo {*|gpu3d_gxfront:u_front|gpu3d_ram*:g_*.u_ent|*~portb*}
            {*|gpu3d_gxrom_up*d:g_romdp.*|*~porta_address_reg*} 0.80
    gx_pcd  {*|gpu3d_gxrom_up3m*d:g_romdp.*|*rd0*~porta* *|gpu3d_gxrom_up3m*d:g_romdp.*|*rd1*~porta*}
            {*|gpu3d_gxeng:u_eng|g_sp.pc_d*} 0.70
    gx_pf   {*|gpu3d_gxfront:u_front|p[*]* *|gpu3d_gxfront:u_front|f[*]*}
            {*|gpu3d_gxfront:u_front|f[*]* *|gpu3d_gxfront:u_front|p[*]*} 0.70
    a9_mcl  {*|arm9_core:g_a9c.u_core9|cpsr_s[*]*}
            {*|arm9_core:g_a9c.u_core9|mcl[*]*} 0.70
    a9_kc   {*|arm9_core:g_a9c.u_core9|q_hpc[*]*}
            {*|arm9_core:g_a9c.u_core9|kconst[*]*} 0.70
    gx_pu   {*|gpu3d_gxeng:u_eng|g_pu.pl[*]* *|gpu3d_gxeng:u_eng|pi[*]*}
            {*|gpu3d_gxrom_up3m*d:g_romdp.g_p3m*.u_rom|*rd*~porta_address_reg* *|gpu3d_gxeng:u_eng|g_pu.pcq*} 0.70
    a7_ic   {*|nds_arm7_port:g_a7c.u_p7|nds_tdp40:g_ic4.g_w[*].u_ic|*}
            {*|arm7_ds:g_a7ds.u_a7|d_ins[*]*} 1.00
    a9_mq   {*|arm9_mem:u_mem9|arm9_ram:u_dtag|* *|arm9_mem:u_mem9|mr_cut*}
            {*|arm9_core:g_a9c.u_core9|mq_a[*]* *|arm9_core:g_a9c.u_core9|mq_b[*]*} 0.70
    a9_wa   {*|arm9_core:g_a9c.u_core9|*g_rfk*.rfm*}
            {*|arm9_mem:u_mem9|w_addr[*]* *|arm9_core:g_a9c.u_core9|cpsr_s[*]* *|arm9_mem:u_mem9|arm9_ram:u_itcm|*} 0.70
    gx_entq {*|gpu3d_gxfront:u_front|gpu3d_ram*:g_ent.u_ent|*}
            {*|gpu3d_gxeng:u_eng|gpu3d_lram:g_sp.u_tq|* *|gpu3d_gxeng:u_eng|gpu3d_lram:g_sp.u_wq|*} 0.45
  } {
    set src [get_keepers -nowarn $launch]
    set dst [get_keepers -nowarn $latch]
    set from_n [get_collection_size $src]
    set to_n [get_collection_size $dst]
    if {$from_n > 0 && $to_n > 0} {
      set_max_delay -from $src -to $dst [expr {$period_sys - $margin}]
    }
    post_message -type info "Card v9 fitter setup $label: $from_n -> $to_n, margin $margin ns"
  }


}

SDC
sed -i "s|APF_DIR|$apf|; s|DS_T1_NS|${DS_T1_NS:-1.0}|" ds.sdc
# SDRAM pin timing (Pocket board): chip clock on dram_clk, read capture, command/data outputs
cat "$root/rtl/pocket/nds_sdram_io.sdc" >> ds.sdc

if [ "${DS_PREQUEUE:-0}" = 1 ]; then
  # pre-queue gate: synthesis (RAM inference in map.log/map.rpt) and the SDC
  # read on the post-map netlist (its own assertions, ignored filters and
  # assignments, every constraint's collection); no fit (tools/ds/prequeue.py)
  set +e
  quartus_map $top > map.log 2>&1
  rc=$?
  if [ $rc -eq 0 ]; then
    cat > pq_sdc.tcl <<'TCL'
project_open apf_top
create_timing_netlist -post_map
read_sdc
update_timing_netlist
report_clocks -file pq_clocks.txt
TCL
    if [ "${PQ_RECEIPT_TEST:-0}" = 1 ]; then
      echo "source ${PQ_RECEIPT_TCL:-$root/tools/fit/timing_receipt.tcl}" >> pq_sdc.tcl
      echo "timing_receipt pq_timing_receipt.txt" >> pq_sdc.tcl
    fi
    quartus_sta -t pq_sdc.tcl > pq_sdc.log 2>&1
    rc=$((rc | ($? << 4)))
  fi
  echo $rc > pq.rc
  exit $rc
fi

set +e
quartus_map $top > map.log 2>&1 && quartus_fit $top > fit.log 2>&1 && quartus_asm $top > asm.log 2>&1 && quartus_sta $top > sta.log 2>&1
rc=$?; set -e
echo $rc > chain.rc
if [ $rc -ne 0 ]; then
  echo "RESULT ds s$seed$qmode: quartus failed (rc $rc)" | tee result.txt
  grep -a -h "^Error (" map.log fit.log asm.log sta.log 2>/dev/null | sed 's/ Check for.*//; s/ File: .*//' | head -20
  exit 1
fi
# the worst paths of every clock, for the record (a failing fit names its paths)
cat > worst_paths.tcl <<'TCL'
project_open apf_top
create_timing_netlist
read_sdc
update_timing_netlist
foreach_in_collection c [all_clocks] {
  set n [get_clock_info -name $c]
  report_timing -setup -to_clock $n -npaths 8 -detail summary -file worst_paths.txt -append -panel_name "setup $n"
  report_timing -hold -to_clock $n -npaths 3 -detail summary -file worst_paths.txt -append -panel_name "hold $n"
}
# deep view for timing closure: worst path per endpoint, and full paths of the worst pairs overall and per unit
foreach c {5 7} {
  set n "ic|core_pll|pll|general\[$c\].gpll~PLL_OUTPUT_COUNTER|divclk"
  report_timing -setup -to_clock $n -npaths 6000 -nworst 1 -detail summary -file timing_endpoints.log -append -panel_name "endpoints $c"
  report_timing -setup -to_clock $n -npaths 12 -pairs_only -detail path_only -file timing_detail.log -append -panel_name "worst $c"
}
foreach g {u_mem9 u_p7 u_core u_a7 g_a7ds.u_a7 u_dma u_fabric u_gpu2d u_ppu g_3d.u_gpu3d u_sound u_rf} {
  set r [get_registers -nowarn "*|$g|*"]
  if {[get_collection_size $r] > 0} {
    report_timing -setup -to $r -npaths 3 -pairs_only -detail path_only -file timing_detail.log -append -panel_name "to $g"
  }
}
# setup in every corner: the default one is not always the worst (#372 failed
# only at Slow 1100mV 0C)
foreach cond [get_available_operating_conditions] {
  set_operating_conditions $cond
  update_timing_netlist
  foreach_in_collection c [all_clocks] {
    set n [get_clock_info -name $c]
    report_timing -setup -to_clock $n -npaths 3 -detail summary -file worst_paths.txt -append -panel_name "setup $n ($cond)"
  }
}
# hold is worst at the fast corner (#63 failed hold there only)
foreach cond [get_available_operating_conditions] {
  if {[string match "*MIN_FAST*" $cond] || [string match "*fast*" [string tolower $cond]]} {
    set_operating_conditions $cond
    update_timing_netlist
    foreach_in_collection c [all_clocks] {
      set n [get_clock_info -name $c]
      report_timing -hold -to_clock $n -npaths 4 -detail summary -file worst_paths.txt -append -panel_name "hold $n ($cond)"
    }
  }
}
TCL
# TNS and failing endpoints per clock and cone in every corner (AGENTS.md "Plan and fit process" rule 3)
echo "source $root/tools/fit/timing_receipt.tcl" >> worst_paths.tcl
echo "timing_receipt timing_receipt.txt" >> worst_paths.tcl
quartus_sta -t worst_paths.tcl > worst_paths.log 2>&1 || true
field() { grep -a -m1 "^; $1" "$2" 2>/dev/null | awk -F';' '{gsub(/^ +| +$/, "", $3); print $3}'; }
labs=$(field "Total LABs:  partially or completely used" output_files/$top.fit.rpt)
alms=$(field "Logic utilization (in ALMs)" output_files/$top.fit.rpt)
bits=$(field "Total block memory bits" output_files/$top.fit.rpt)
worst=$(grep -a -A1 "^Type *:" output_files/$top.sta.summary | awk '/^Slack/{print $3}' | sort -g | head -1)
timing=FAIL; [ -n "$worst" ] && awk -v s="$worst" 'BEGIN{exit !(s+0 >= 0)}' && timing=PASS
# unconstrained-path and ignored-constraint counts, for the record
grep -a -i "ignored\|Warning (332174)\|Warning (332049)" sta.log | head -10 > sta_warnings.txt || true
# registers Quartus made constant (#55: set-only flags became "Stuck at VCC");
# simulation honours initial values and cannot see this
grep -a "Stuck at" output_files/$top.map.rpt | grep -a "core_top:ic|" > stuck_registers.txt || true
stuck=$(wc -l < stuck_registers.txt)
# map ALUTs per top-level block, for the area table (docs/phase2-integration.md)
grep -a -E "^; +\|(core_top|nds_top|arm_cpu|nds_sys|nds_disp|gpu2d|nds_fabric|nds_vram|nds_io|nds_cart|nds_spi|nds_rtc|nds_arm7_port|nds_video|nds_apf_host|nds_cart_cache|nds_sdram|nds_psram|psx_psram_pair)[:|]" \
  output_files/$top.map.rpt | head -60 > area_blocks.txt || true
echo "RESULT ds s$seed$qmode: ${labs%% /*} LABs, timing $timing (worst slack $worst ns, all corners and analyses), ALMs ${alms%% (*}, block bits ${bits%% (*}, registers stuck at a constant: $stuck" | tee result.txt
# memories Quartus built as logic instead of RAM (#357: 400 ALMs unnoticed)
python3 "$root/tools/fit/ramcheck.py" output_files/$top.fit.rpt > ramcheck.txt 2>&1 || true
grep -v '^ramcheck:' ramcheck.txt | sed 's/^/RAMCHECK /' | tee -a result.txt || true
tail -1 ramcheck.txt | tee -a result.txt || true
if [ -s timing_receipt.txt ]; then python3 "$root/tools/fit/timing_summary.py" timing_receipt.txt | tee -a result.txt || true
else echo "TIMING receipt missing (worst_paths.log)" | tee -a result.txt; fi
[ "$timing" = PASS ] || exit 1
python3 "$root/tools/ds/package.py" output_files/$top.rbf package
