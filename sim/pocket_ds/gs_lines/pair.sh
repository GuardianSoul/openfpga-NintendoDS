#!/bin/bash
# pair.sh: run.sh twice side by side: off = 090's source as it is, on = G2D_VRL 9. The second build starts when the first one is done
cd "$(dirname "$0")"; G=$PWD/../../../build/gs; mkdir -p $G/off $G/on
./run.sh off > $G/off/rc 2>&1 & a=$!
while kill -0 $a 2>/dev/null && ! grep -aq "video frame 1:" $G/off/log 2>/dev/null; do sleep 10; done
kill -0 $a 2>/dev/null || { echo "off ended early"; cat $G/off/rc; tail -5 $G/off/log; exit 1; }
./run.sh on --core-param G2D_VRL=9 > $G/on/rc 2>&1; wait $a
for n in off on; do echo "$n: $(cat $G/$n/rc) $(grep -ac 'LATE 2D frame' $G/$n/log) lines dropped, $(ls $G/$n/shots | wc -l) pictures"; done
