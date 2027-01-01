#!/usr/bin/env bash
# The logic of each DS rule of 2026-12-30, estimated (tools/ds/yosys_size.sh) with the card's settings: dstrip_size.sh
cd "$(dirname "$0")/../.."; Z=tools/ds/yosys_size.sh; C="CAPTURE=1 CAP_DS=1 PAN_W0=1 BUSY_RAM=1 TM=63"; S=rtl/sound/sound.sv
i=0; o=$(mktemp -d)
r() { i=$((i+1)); $Z "$@" > $o/$(printf %02d $i) 2>&1 & [ $((i % 4)) = 0 ] && wait; }
r "sound, all off" sound "$C HOLD_DS=1" $S
r "sound, SHORT_DS" sound "$C HOLD_DS=1 SHORT_DS=1" $S
r "sound, LAST_DS" sound "$C HOLD_DS=1 LAST_DS=1" $S
r "sound, HOLD_DS 2" sound "$C HOLD_DS=2" $S
r "sound, all three" sound "$C HOLD_DS=2 SHORT_DS=1 LAST_DS=1" $S
Y="rtl/sys/sys_irq.sv rtl/sys/sys_timers.sv rtl/sys/sys_ipc.sv rtl/sys/sys_math.sv rtl/sys/sys_dma.sv rtl/sys/nds_sys.sv"
for d in 0 1; do r "nds_sys, IPC_DS $d" nds_sys "RG1=1 IPC_DS=$d" $Y; done
wait; cat $o/*; rm -rf $o
