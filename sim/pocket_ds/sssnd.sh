#!/bin/bash
# The sound channels' places through a save state and its load (sw/tests/sssnd): the whole core.
#   sim/pocket_ds/sssnd.sh OUT RUN...    RUN: good | start (SS_PLACE_MUT: every channel from its start; must FAIL)
# OUT/exp: melonDS's state of the running ROM (census --export-clean OUT/exp --export-after 6, then sim/ds/state_import.py). RUN_ARGS: more for run.py
set -u; cd "$(dirname "$0")/../.."; D=$(realpath -m "$1"); shift; mkdir -p "$D"; export SIM_CFLAGS=${SIM_CFLAGS:--O2}
for r; do
  case $r in good) d="" ;; start) d=-DSS_PLACE_MUT ;; *) exit 2 ;; esac
  CDEF=$d MAIN=0x10000 WAIT=0 bash sw/savestate/build.sh "$D/ssb-$r" "$D/$r.bin" > /dev/null || exit 1
  echo "== $r $(date +%T)"
  nice -n 10 python3 -u sim/pocket_ds/run.py --nodebug --import "$D/exp" --rom build/ds-tests/sssnd.nds --frames "${FRAMES:-70}" --ss-prog "$D/$r.bin" --out "$D/run-$r" ${RUN_ARGS:-} \
    --plus stop_done --plus timeout_ms=5000 --plus "sndrec=$D/$r.txt" --plus sndrec_lo=02310000 --plus sndrec_hi=02310020 --plus sndrec_every=1 \
    --plus ss_rest=65536 --plus ss_try --plus "ss_save=${SAVE:-14}" --plus "ss_out=$D/$r.hex" --plus ss_again --plus "ss_load=${LOAD:-34}" --plus "ss_in=$D/$r.hex" > "$D/$r.log" 2>&1
  echo "rc $? $(date +%T)"; grep -aE "^SS|TIMEOUT|atal|rror" "$D/$r.log" | grep -avE "^SS [0-9]+ frame" | cut -c1-300
  a=$(grep -aoE "^SS (save|load) answer [0-9]" "$D/$r.log" | tr '\n' ' ')        # (no save, no load: nothing was tested)
  [ "$a" = "SS save answer 2 SS load answer 2 " ] || { echo "FAIL: the save or the load did not happen: ${a:-no answer}"; continue; }
  python3 sim/pocket_ds/sssnd.py "$D/$r.txt"
done
