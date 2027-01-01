#!/usr/bin/env bash
# nds_io + nds_sys with one RAM for the registers, the IPC FIFOs and the I/O mirror (GL_CUT 256) against revision REF's two
# blocks (tb_ioram.sv):  sim/sys/ioram/ioram.sh [REF=84dede718] [cycles=3000000] [seed=1]
# MUT=NAME (IO_MRX_MISS_MUT, SYS_RG1_{HALF,MASK,GNT,FF}_MUT, SYS_IPC_XP_MUT, IO_MR15_MUT): the new side's planted bug, which must DIFFER.
# ALL=1: the check with seeds 1-4, then every planted bug. MA1=1: the new side with the serial divider too (GL_CUT 512)
# RGL=1: the new side with the CPU's words from one block (nds_sys RGL); its planted bugs are SYS_RGL_{HI,ROW}_MUT
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
ref=${1:-84dede718} cycles=${2:-3000000} seed=${3:-1}
if [ -n "${ALL:-}" ]; then
    unset ALL
    for s in 1 2 3 4; do "$0" "$ref" "$cycles" $s; done
    for m in IO_MRX_MISS_MUT IO_MR15_MUT SYS_RG1_HALF_MUT SYS_RG1_MASK_MUT SYS_RG1_GNT_MUT SYS_RG1_FF_MUT SYS_IPC_XP_MUT ${RGL:+SYS_RGL_HI_MUT SYS_RGL_ROW_MUT}; do
        MUT=$m "$0" "$ref" 300000 1 | tail -1 | sed "s/^/$m: /"; done
    exit 0
fi
verilator=${VERILATOR:-build/tools/oss-cad-suite/bin/verilator}
work=$root/build/ioram${MA1:+_ma$MA1}${RGL:+_rgl$RGL}${MUT:+/$MUT}; mkdir -p "$work/old"
files="sys/sys_ram sys/sys_irq sys/sys_timers sys/sys_ipc sys/sys_math sys/sys_dma sys/nds_sys ds/nds_io"
if [ ! -x "$work/obj/Vtb_ioram" ] || [ -n "${REBUILD:-}" ] || [ -n "$(find "$root"/rtl/sys "$root/rtl/ds/nds_io.sv" "$root/sim/sys/ioram" -newer "$work/obj/Vtb_ioram")" ]; then
    names=$(for f in $files; do git -C "$root" show "$ref:rtl/$f.sv"; done | sed -nE 's/^module +([a-z0-9_]+).*/\1/p' | sort -u | paste -sd'|')
    for f in $files; do git -C "$root" show "$ref:rtl/$f.sv" | sed -E "s/_MUT\b/_MUT_OLD/; s/\b($names)\b/old_\1/g; s/\.reg_gnt\(!cpu_rg\)/.reg_gnt(!(cpu_rg || tb_ioram.n_rg))/" > "$work/old/${f##*/}.sv"; done
    grep -q 'tb_ioram.n_rg' "$work/old/nds_sys.sv"
    nice -n 10 "$verilator" --binary --timing -j 4 -O3 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-PINMISSING ${MUT:+-D$MUT} -GMA1=${MA1:-0} -GRGL=${RGL:-0} --top-module tb_ioram --Mdir "$work/obj" \
        "$root/rtl/ds/nds_ram.sv" "$root/rtl/ds/nds_dsp_add.sv" "$root/rtl/ds/nds_dsp_add2.sv" $(for f in $files; do echo "$work/old/${f##*/}.sv $root/rtl/$f.sv"; done) \
        "$root/sim/sys/ioram/tb_ioram.sv" > "$work/v.log" 2>&1 || { grep -E '%Error|error:' "$work/v.log" | head -20; exit 2; }
fi
"$work/obj/Vtb_ioram" +cycles=$cycles +seed=$seed | grep -vE '^- |^SLEEP|^$'
