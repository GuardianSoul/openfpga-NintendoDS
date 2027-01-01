#!/bin/bash
# sw/tests/mainfill in the whole core: DMA into main RAM beside the ARM7 and the 3D store, data and time.
# sim/pocket_ds/mainfill.sh OUT PARAMS...    PARAMS: "off" or NAME=V[,NAME=V...]   (make build/ds-tests/mainfill.nds first)
set -u; cd "$(dirname "$0")/../.."; D=$(realpath -m "$1"); shift; mkdir -p "$D"; export SIM_CFLAGS=${SIM_CFLAGS:--O2}
for r; do
  p=(); [ "$r" = off ] || for x in ${r//,/ }; do case $x in -D*) p+=(--define "${x#-D}") ;; *) p+=(--core-param "$x") ;; esac; done
  t=${r//[,=]/_}; echo "== $r $(date +%T)"
  $([ "$(nice)" -ge 10 ] || echo nice -n 10) python3 sim/pocket_ds/run.py --nodebug --rom "${ROM:-build/ds-tests/mainfill.nds}" --frames "${FRAMES:-160}" --out "$D/run-$t" --obj-root "$D/obj" \
    "${p[@]}" --plus skipfw ${PLUS:+--plus ${PLUS//,/ --plus }} ${NB:+--no-build} --plus stop_done --plus timeout_ms=9000 > "$D/$t.log" 2>&1
  echo "rc $? $(date +%T)"; grep -aE "^result|^value|^PASS|^FAIL|^sndload|TIMEOUT|atal|rror" "$D/$t.log" | cut -c1-330
done
