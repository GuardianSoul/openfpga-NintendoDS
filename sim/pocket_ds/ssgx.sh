#!/bin/bash
# A save state asked for, and loaded, while a game holds part of a 3D command (sw/tests/ssgx): the whole core. The ROM checks every round's clip
# matrix itself; "BAD ROUNDS" must be 0.
#   sim/pocket_ds/ssgx.sh OUT RUN...    RUN: good | nowfi (SS_WFI_MUT: a save at any quiet frame) | nosync (SS_SYNC_MUT: a load ends no command); both must FAIL
# OUT/exp: melonDS's state of the running ROM (census --export-clean OUT/exp --export-after 6, then sim/ds/state_import.py). RUN_ARGS: more for run.py
# (--obj-root DIR --no-build). The program is built for 64 KB of main RAM and no wait for the DS's sleep; the bench carries the rest (+ss_rest)
set -u; cd "$(dirname "$0")/../.."; D=$(realpath -m "$1"); shift; mkdir -p "$D"; export SIM_CFLAGS=${SIM_CFLAGS:--O2}
make -s build/ds-tests/ssgx.nds > /dev/null 2>&1 || exit 1
for r; do
  case $r in good) d="" ;; nowfi) d=-DSS_WFI_MUT ;; nosync) d=-DSS_SYNC_MUT ;; *) exit 2 ;; esac
  CDEF=$d MAIN=0x10000 WAIT=0 bash sw/savestate/build.sh "$D/ssb-$r" "$D/$r.bin" > /dev/null || exit 1
  echo "== $r $(date +%T)"
  nice -n 10 python3 -u sim/pocket_ds/run.py --nodebug --import "$D/exp" --rom build/ds-tests/ssgx.nds --frames "${FRAMES:-90}" --ss-prog "$D/$r.bin" --out "$D/run-$r" ${RUN_ARGS:-} \
    --plus stop_done --plus timeout_ms=5000 --plus ss_rest=65536 --plus ss_try --plus "ss_save=${SAVE:-8}" --plus "ss_out=$D/$r.hex" --plus ss_again --plus "ss_load=${LOAD:-28}" --plus "ss_in=$D/$r.hex" > "$D/$r.log" 2>&1
  echo "rc $? $(date +%T)"; grep -aE "^SS|^result|^value|^PASS|^FAIL|TIMEOUT|atal|rror" "$D/$r.log" | grep -avE "^SS [0-9]+ frame" | cut -c1-300
done
