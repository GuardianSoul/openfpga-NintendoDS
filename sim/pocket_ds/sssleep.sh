#!/usr/bin/env bash
# sssleep.sh OUT [RUN...]: save states of a game that sleeps when the lid is closed (sw/tests/dssleep, its last part) with nds_top SLEEP_DS: the
# Pocket's bench (+ss_nosvw: a save waits for no write of the game's save, 64 frames from the start). rows, rows0, rows14: the DS's rows. save, load (of save's state), lid (the menu's lid closed around the save), off (SLEEP_DS off), bug (asleep under the save program).
set -u; cd "$(dirname "$0")/../.."; D=$(realpath -m "$1"); shift; mkdir -p "$D"; bad=0; export SIM_CFLAGS=${SIM_CFLAGS:--O2}
[ -f "$D/ss64.bin" ] || MAIN=0x10000 WAIT=1 bash sw/savestate/build.sh "$D/ssb" "$D/ss64.bin" > /dev/null || exit 1
one() {
  local r=$1 want=PASS a; shift
  case $r in
    save) a=(--plus ss_save=6 --plus "ss_out=$D/s.hex" --plus "sscopy_out=$D/s.copy") ;;
    load) a=(--plus ss_load=6 --plus "ss_in=$D/s.hex" --plus "sscopy_in=$D/s.copy") ;;
    lid)  a=(--plus ss_save=22 --plus "ss_out=$D/l.hex" --plus lid_on=18 --plus lid_off=34) ;;
    # the DS's rows (R436): asleep 6 frames by the menu's lid, then until START; rows0 off, rows14 the three planted bugs together, each with
    # its own checks: the ARM9 runs on (2, 3), the display's interrupts and DMA go on (4, 5), the timers run on (0, 8, 11)
    rows)   a=(--plus lid_on=2 --plus lid_off=6 --plus startkey_frame=47 --plus startkey_frames=5) ;;
    rows0)  a=(--plus slp_mut=1 --plus lid_on=2 --plus lid_off=6 --plus startkey_frame=47 --plus startkey_frames=5); want=FAIL ;;
    rows14) a=(--plus slp_mut=14 --plus lid_on=2 --plus lid_off=6 --plus startkey_frame=47 --plus startkey_frames=5); want=FAIL ;;
    off)  a=(--plus slp_mut=1 --plus ss_save=6 --plus "ss_out=$D/o.hex") ;;
    bug)  a=(--plus slp_mut=16 --plus ss_save=6 --plus "ss_out=$D/b.hex"); want=FAIL ;;
  esac
  local s=$SECONDS
  nice -n 10 python3 sim/pocket_ds/run.py --nodebug --rom build/ds-tests/dssleep.nds --frames "${FRAMES:-120}" --ss-prog "$D/ss64.bin" --out "$D/run-$r" --obj-root "$D/obj" --define SLEEP_SIM \
    --core-param SLEEP_DS=1 --core-param VCM_DS=1 --plus skipfw --plus ss_rom --plus stop_done --plus ss_short --plus ss_nosvw --plus timeout_ms=9000 --plus ss_rest=65536 "$@" "${a[@]}" > "$D/$r.log" 2>&1
  echo "== $r: rc $?, $((SECONDS - s)) s (wanted $want)"; grep -aE "^SS|^result|^value|^PASS|^FAIL|TIMEOUT|atal|SLEEP:" "$D/$r.log" | grep -avE "^SS [0-9]+ frame" | cut -c1-300 | tail -${LINES_:-14}
}
if [ $# = 0 ]; then one save; one load --no-build & one lid --no-build & wait; one off --no-build & one bug --no-build & wait; else for r; do one $r ${NOB:+--no-build}; done; fi
