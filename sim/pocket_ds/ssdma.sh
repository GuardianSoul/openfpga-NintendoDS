#!/bin/bash
# A save state taken while both CPUs' DMAs write registers (sw/tests/ssdma), then loaded: the whole core. With OUT/exp (melonDS's
# state of the running ROM: census --export-clean OUT/exp --export-after 4, then sim/ds/state_import.py) the DMAs run from video
# frame ~10; without it a cold boot (about 60 frames before the ROM runs).
#   sim/pocket_ds/ssdma.sh OUT RUN...     RUN: save-SET, load-SET-FROM (SET's core loads the state FROM's core saved), mut-SET-DEFINE
# SET: 060 (every switch off), six, eight. The program is built for 64 KB of main RAM (the ROM's own), the bench carries the rest (+ss_rest).
set -u; cd "$(dirname "$0")/../.."; D=$(realpath -m "$1"); shift; mkdir -p "$D"; export SIM_CFLAGS=${SIM_CFLAGS:--O2}
make -s build/ds-tests/ssdma.nds > /dev/null || exit 1
[ -f "$D/ss64.bin" ] || MAIN=0x10000 WAIT=1 bash sw/savestate/build.sh "$D/ssb" "$D/ss64.bin" > /dev/null || exit 1
room() { until [ "$(awk '/MemAvailable/{print int($2/1048576)}' /proc/meminfo)" -ge 14 ] && [ "$(cut -d. -f1 /proc/loadavg)" -lt "${LIM:-28}" ]; do sleep 20; done; }
par() { local p=""; case $1 in six|eight) p="SS_Q=1 GX_SKID2=1 GX_NOGAP=1 GX_EFLOOR=1 DMA_RAW=1 PSRAM_B16=1" ;; esac; [ "$1" = eight ] && p="$p VR_PDRAIN=1 VR_EP=4"; for x in $p; do printf -- '--core-param %s ' "$x"; done; }
B=(--plus skipfw --plus ss_rom); [ -f "$D/exp/import.txt" ] && B=(--import "$D/exp")
for r; do
  IFS=- read -r kind set from <<< "$r"; a=()
  case $kind in
    save) a=(--plus ss_save=2 --plus "ss_out=$D/$set.hex" --plus "sscopy_out=$D/$set.copy") ;;
    load) a=(--plus ss_load=2 --plus "ss_in=$D/$from.hex" --plus "sscopy_in=$D/$from.copy") ;;
    mut)  a=(--define "$from" --plus ss_save=2 --plus "ss_out=$D/mut.hex" --plus sscopy_stop) ;;
  esac
  room; echo "== $r $(date +%T)"; s=$SECONDS
  nice -n 10 python3 sim/pocket_ds/run.py --nodebug --rom build/ds-tests/ssdma.nds --frames "${FRAMES:-160}" --ss-prog "$D/ss64.bin" --out "$D/run-$r" --obj-root "$D/obj" \
    $(par "$set") "${B[@]}" --plus stop_done --plus timeout_ms=9000 --plus ss_rest=65536 "${a[@]}" > "$D/$r.log" 2>&1
  echo "rc $?, $((SECONDS - s)) s"
  grep -aE "^SS|^result|^value|^PASS|^FAIL|TIMEOUT|atal|rror" "$D/$r.log" | grep -avE "^SS [0-9]+ frame" | cut -c1-420
done
