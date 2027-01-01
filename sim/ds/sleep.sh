#!/usr/bin/env bash
# sleep.sh: the DS's sleep (nds_top SLEEP_DS, docs/ds-rules.md R436) in the whole DS (tb_ds) with the card's parameters: sw/tests/dssleep, the lid
# closed in frames 20 to 32 and a key in frames 40 to 42. On, every check passes; off, and with each planted bug, it must fail.
# NOT USABLE as it stands (2026-12-31): tb_ds does not start a game with the card's parameters, on or off (the ARM9 ends in its exception vectors
# in the boot program); sim/pocket_ds/sssleep.sh rows, rows0, rows14 do this test.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1; w=build/sleep; mkdir -p $w; bad=0; R=${ROMS:-$HOME/Git/NDS_Pocket/roms}
python3 tools/ds/pocket_params.py GPU3D=0 SLEEP_DS=1 VCM_DS=1 | grep -v '^DS_B=' > $w/args; echo "DS_B=$w/ds" >> $w/args; printf 'DS_CLK2X=1\nVERILATOR=%s\n' "$PWD/tools/verilator-locked" >> $w/args    # (without the 3D: its RAM model needs --timing)
sed -i 's/^DS_G=/DS_G=+define+SLEEP_SIM --no-timing /' $w/args; mkdir -p $w/ds
[ -x $w/ds/obj/Vnds_top ] || xargs -d '\n' -a $w/args make -s ds-sim > $w/make.log 2>&1 || { echo "build failed"; tail -5 $w/make.log; exit 1; }
# (the error limit: arm9_mem's check of its register address fails in the first clocks, before the reset, and would end the run)
run() { timeout 3600 nice $w/ds/obj/Vnds_top --rom build/ds-tests/dssleep.nds --bios9 $R/bios9.bin --bios7 $R/bios7.bin --firmware $R/firmware.bin --frames ${FRAMES:-64} --lid 20 32 --keys "40 42 A" --result --quiet +slp_mut=$1 +verilator+error+limit+1000000 > $w/$1.txt 2>&1; }
if [ -n "${ONE:-}" ]; then for m in 0 1 2 4 8; do run $m; done; else run 0 & run 1 & wait; run 2 & run 4 & wait; run 8; fi    # (ONE=1: one at a time)
for m in 0 1 2 4 8; do
    n=$(case $m in 0) echo on ;; 1) echo off ;; 2) echo "bug: the ARM9 runs on" ;; 4) echo "bug: display interrupts and DMA go on" ;; 8) echo "bug: the timers run on" ;; esac)
    r=$(grep -oE '^(PASS|FAIL)$' $w/$m.txt | tail -1); [ $m = 0 ] && want=PASS || want=FAIL
    [ "$r" = $want ] && echo "$n: $r, as it must; not as the DS: $(grep BAD $w/$m.txt | awk '{printf "%s%s ", $2, $5}')" || { echo "$n: BAD, ${r:-no result}"; bad=1; }
    { [ $m = 0 ] || [ "$r" != $want ]; } && grep -E "check|result|SLEEP" $w/$m.txt | head -30
done
[ $bad = 0 ] && echo "SLEEP PASS" || { echo "SLEEP FAIL"; exit 1; }
