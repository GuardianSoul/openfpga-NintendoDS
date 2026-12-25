#!/usr/bin/env bash
# The part of run.sh and a7cuts_test.sh that runs on the Laptop, in groups side by side (six simulations at most; the builds one at
# a time by the lock). Each group in its own copy of the tree, since the scripts share build/. Logs: build/room_cuts/lap/GROUP.log
#   tools/laptop-run.sh TREE -- bash sim/room_cuts/laptop.sh
set -uo pipefail
cd "$(dirname "$0")/../.."; root=$PWD; L=$root/build/room_cuts/lap; W=${root}-g; mkdir -p "$L"; rm -f "$L"/*.log
g() { # GROUP COMMAND...
    local n=$1 d=$W$1; shift; mkdir -p "$d"
    rsync -a --exclude /build/room_cuts --exclude /build/cyc_lockstep --exclude obj "$root/" "$d/" && cd "$d" && "$@" > "$L/$n.log" 2>&1
    echo "== group $n ended, code $?, $(date +%T)" >> "$L/$n.log"
}
r() { ONLY=$1 bash sim/room_cuts/run.sh; }
g a9a r "a9_all a9_mulh a9_off a9_mulhc_m a9_mulhs_m a9_mulhw_m" &
g a9b r "a9_cmok a9_req1 a9_rbs a9_cmok_m a9_req1_m a9_req1w_m a9_rbs_m" &
g a7 bash sim/arm/tools/a7cuts_test.sh &
g cart r "cart_qa cart_land cart_qa_m" &
wait; tail -n 3 "$L"/*.log
