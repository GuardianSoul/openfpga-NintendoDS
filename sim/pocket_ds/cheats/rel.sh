#!/bin/bash
# The cheats on a release tree, two simulations at once: the restart beside the test game (16 checks), then a game without a cheat file with
# CHEATS 1 against 0 (24 frames). build/cheats/rel.txt has the verdicts as they come
cd "$(dirname "$0")/../../.."; S=sim/pocket_ds/cheats/run_all.sh; O=build/cheats; mkdir -p $O; export SIM_CFLAGS="-O2 -march=native"; rm -f $O/rel.txt
say() { echo "$(date +%H:%M) $*" | tee -a $O/rel.txt; }
v() { say "== $1"; grep "CHEATS on\|RESTART\|^PASS\|^FAIL\|^result\|FATAL\|rror\|TIMEOUT" $O/$1.log | cut -c1-160 | tail -12 | tee -a $O/rel.txt; }
bash $S build 1 > $O/build1.log 2>&1 || { say "build 1 failed"; tail -5 $O/build1.log; exit 1; }; say "built with CHEATS 1"
{ bash $S run restart; v restart; } & r=$!; { bash $S run on; v on; } & a=$!
bash $S build 0 > $O/build0.log 2>&1 || { say "build 0 failed"; tail -5 $O/build0.log; }; say "built with CHEATS 0"
wait $a; bash $S run base; bash $S run off1; v base; v off1
f() { grep "^\[.*video frame" $O/$1.log; }
[ "$(wc -l < $O/base.pc)" -gt 10000 ] && cmp $O/off1.pc $O/base.pc && say "ARM9: CHEATS 1 without a file = CHEATS 0, $(wc -l < $O/base.pc) lines of its trace"
[ "$(f base | wc -l)" -gt 10 ] && diff <(f off1) <(f base) > /dev/null && say "both CPUs' instruction counts and PCs the same at each of $(f base | wc -l) frames"
wait $r; say done
