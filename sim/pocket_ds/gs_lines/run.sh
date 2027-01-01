#!/bin/bash
# run.sh OUT [run.py options, e.g. --core-param G2D_VRL=9]
# 090 (daa69c02f), the Golden Sun battle state: RIGHT+LEFT three times, then A (Attack) + B three times (keys.txt); dropped 2D lines (stat_late). One run
cd "$(dirname "$0")/../../.."; D=$PWD/build/gs; O=$D/${1:?OUT}; shift; mkdir -p $O/shots; export SIM_CFLAGS="-O2 -march=native"
[ "$(free -g | awk '/^Mem/{print $7}')" -ge 12 ] || { echo "under 12 GB free"; exit 3; }
[ "$(df -BG --output=avail /home | tail -1 | tr -dc 0-9)" -ge 30 ] || { echo "disk short"; exit 3; }
python3 -u sim/pocket_ds/run.py --nodebug --rom-aw 27 --obj-root $O/obj --rom /home/user/Git/NDS_Pocket/roms/gsdd.nds --define G2D_WHY --import $D/exp --sav $D/game.sav --frames 230 --shots $O/shots --out $O/run \
  --ss-prog $D/ss16k_fix.bin --plus timeout_ms=9000 --plus ss_load=1 --plus ss_in=$D/st.hex --plus ss_rest=16384 --plus g3dperf --plus latelog --plus keyseq=$PWD/sim/pocket_ds/gs_lines/keys.txt --plus g2dall --plus g2dwhy=$O/g2dwhy.txt --plus g2dvw=$O/vw.txt "$@" > $O/log 2>&1 &
p=$!
while kill -0 $p 2>/dev/null; do sleep 30
  if grep -aq "video frame 40:" $O/log && ! grep -aq "SS program ends" $O/log; then echo "load did not end"; kill $(pgrep -P $p) $p; fi; done
wait $p; echo "rc $? $(date +%T)"
