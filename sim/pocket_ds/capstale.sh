#!/bin/bash
# Does the whole core's ARM9 see captured words (sw/tests/capstale)? From melonDS's state of the ROM, OUT/exp (census --export-clean
# --export-after 2, sim/ds/state_import.py).    sim/pocket_ds/capstale.sh OUT PARAMS...    PARAMS: "off" or NAME=V[,NAME=V...]
set -u; cd "$(dirname "$0")/../.."; D=$(realpath -m "$1"); shift; export SIM_CFLAGS=${SIM_CFLAGS:--O2}
for r; do
  p=(); [ "$r" = off ] || for x in ${r//,/ }; do case $x in -D*) p+=(--define "${x#-D}") ;; *) p+=(--core-param "$x") ;; esac; done
  echo "== $r $(date +%T)"
  nice -n 10 python3 sim/pocket_ds/run.py --nodebug --rom build/ds-tests/capstale.nds --frames "${FRAMES:-30}" --out "$D/run-$r" --obj-root "$D/obj" \
    --import "$D/exp" "${p[@]}" --plus stop_done --plus capmon --plus timeout_ms=9000 > "$D/$r.log" 2>&1
  echo "rc $?"; grep -aE "^CAPMON|^result|^value|^PASS|^FAIL|TIMEOUT|atal|rror" "$D/$r.log" | cut -c1-330
done
