#!/bin/bash
# The cheats on the Pocket model (docs/results/cheats-20261222): run_all.sh build N | run NAME. N: the core's CHEATS
cd "$(dirname "$0")/../../.."; R="python3 sim/pocket_ds/run.py --rom build/ds-tests/cheat.nds --plus skipfw --plus noclear --plus stop_done"; O=build/cheats
case $1 in
  build) exec $R --core-param CHEATS=$2 --obj-root $O/c$2 --out $O/c$2 --build-only;;
  run) n=$2; c=1; F=36; r=cheat; case $n in
    on) a="--cheats build/ds-tests/cheat.bin";;                              # every check passes (the game starts in frame 13, 17 more for its checks)
    first) a="--cheats build/ds-tests/cheat.bin --plus cheatfirst";;          # the slots the other way round
    state) F=50; [ -f $O/ss64.bin ] || MAIN=0x10000 WAIT=1 bash sw/savestate/build.sh $O/ssb $PWD/$O/ss64.bin       # saved and loaded before its count of frames
       a="--cheats build/ds-tests/cheat.bin --ss-prog $O/ss64.bin --plus ss_rest=65536 --plus ss_rom --plus ss_save=1 --plus ss_again --plus ss_load=4 --plus ss_out=$O/state.hex --plus ss_in=$O/state.hex";;
    restart) F=90; r=cheatoff; a="--cheats build/ds-tests/cheat.bin --plus clear2 --plus timeout_ms=3000";;   # PWR_RESTART: off after a few frames, on again with the clears, the cheats still on, all checks
    nofile) a="--cheat-prog";;                                                # the program without a file: no trap at all
    off0) c=0; F=30; a="--cheats build/ds-tests/cheat.bin --pctrace $O/off0.pc";;   # the core without CHEATS, everything loaded or not:
    off1) F=24; a="--pctrace $O/off1.pc";;                                    #   CHEATS 1 with nothing loaded runs as
    base) c=0; F=24; a="--pctrace $O/base.pc";; esac                          #   CHEATS 0, clock for clock
    mkdir -p $O/$n; exec ${R/cheat.nds/$r.nds} --core-param CHEATS=$c --obj-root $O/c$c --out $O/$n --no-build --frames $F $a > $O/$n.log 2>&1;;
esac
