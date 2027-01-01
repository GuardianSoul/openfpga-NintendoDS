#!/bin/bash
# The HBlank DMA with the 2D line queue (tb_dma.sv): the right build passes with three random seeds, each planted bug fails with one of the first twelve.
# OUT_DIR (default build/disp-lq-dma), then the names of single cases
set -uo pipefail; cd "$(dirname "$0")/../../.."; B=${1:-build/disp-lq-dma}; mkdir -p "$B"; bad=0; shift; ONLY=" $* "
one() { # NAME PASS|FAIL [sed expression for sys_dma.sv | +define+X] [-GPARAMETER=VALUE ...]
  local t=$1 want=$2 m=${3:-} s=rtl/sys/sys_dma.sv df= v n; [ "$ONLY" = "  " ] || [[ "$ONLY" == *" $t "* ]] || return; mkdir -p "$B/$t"
  case $m in +define*) df=$m;; ?*) sed "$m" "$s" > "$B/$t/sys_dma.sv"; cmp -s "$s" "$B/$t/sys_dma.sv" && { echo "BAD  $t: nothing planted"; bad=1; return; }; s=$B/$t/sys_dma.sv;; esac
  ${VERILATOR:-tools/verilator-locked} --binary --timing --assert -j "${J:-8}" -O3 -Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN --top-module tb_lq_dma $df ${4:-} --Mdir "$B/$t/obj" rtl/gpu2d/gpu2d_pkg.sv rtl/ds/nds_ram.sv \
    rtl/gpu2d/gpu2d_ram.sv rtl/gpu2d/gpu2d_cache.sv rtl/gpu2d/gpu2d_bg.sv rtl/gpu2d/gpu2d_obj.sv rtl/gpu2d/gpu2d.sv rtl/ds/nds_disp_refs.sv rtl/ds/nds_disp.sv rtl/sys/sys_ram.sv rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv "$s" \
    sim/ds/disp_lq/tb_dma.sv > "$B/$t/build.log" 2>&1 || { grep -m5 %Error "$B/$t/build.log" | cut -c1-200; echo "BAD  $t: no build"; bad=1; return; }
  for n in $([ "$want" = PASS ] && echo 1 2 3 || seq 12); do
    "$B/$t/obj/Vtb_lq_dma" +verilator+seed+$n > "$B/$t/run.log" 2>&1
    if grep -q "LQ_DMA PASS" "$B/$t/run.log"; then v=PASS; elif grep -qE "^[ABCDE]: " "$B/$t/run.log" && ! grep -q "NOT EX" "$B/$t/run.log"; then v=FAIL; else v=BROKEN; fi
    [ $v = PASS ] || break
  done
  [ "$want" = PASS ] && grep CHECK "$B/$t/run.log" | cut -c1-420
  if [ $v = "$want" ]; then echo "ok   $t: $v (seed $n) $(grep -m1 -E "^[ABCDE]: " "$B/$t/run.log" | cut -c1-120)"; else echo "BAD  $t: $v (seed $n)"; tail -n 3 "$B/$t/run.log" | cut -c1-300; bad=1; fi; }
one right PASS
one right-lqo-lql PASS '' "-GLQO=1 -GLQL=1"
one right-lqo-lql-lqh PASS '' "-GLQO=1 -GLQL=1 -GLQH=1"
one from-vram-early FAIL +define+DMA_LQV_MUT
one held-by-a-waiting-channel FAIL +define+DMA_LQR_MUT
one enabled-in-the-blank FAIL +define+DMA_LQB_MUT
one pulse-on-a-running-channel FAIL +define+DMA_LQP_MUT
one held-by-an-immediate-one FAIL 's/run\[i\] \&\& (mode\[i\] == 3.d2 \&\& hbm_q\[i\] || hbn_w\[i\])) m_pend/run[i] \&\& (hbm_q[i] || hbn_w[i])) m_pend/'
one enabled-behind-the-hblank FAIL +define+DMA_LQE_MUT
one an-owed-start-forgotten FAIL +define+DMA_LQN_MUT
one two-starts-in-one-clock FAIL +define+DMA_LQ2_MUT
one main-ram-first FAIL 's/|| (LQ ? trig9_hbm : trig9\[2\]) \&\& hbn_w\[i\[1:0\]\];$/|| (trig9[2] || trig9_hbm) \&\& hbn_w[i[1:0]];/; s/else if (LQ ? trig9_hbm \&\& !run\[i\] : trig9\[2\]) hbn_w/else if (trig9[2] || trig9_hbm \&\& !run[i]) hbn_w/'
one set-again-on-every-line FAIL 's/if (LQ \&\& !cpu \&\& (hb_wait || !wdata\[25\])) hb_new\[ch\] <= hb_wait;/if (LQ \&\& !cpu \&\& hb_wait) hb_new[ch] <= hb_wait;/'
[ $bad = 0 ] && echo "ALL AS EXPECTED" || echo "NOT AS EXPECTED"; exit $bad
