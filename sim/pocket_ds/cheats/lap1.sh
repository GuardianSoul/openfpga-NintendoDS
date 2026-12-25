#!/bin/bash
# The restart and the comparison without a file (CHEATS 1 against 0), two simulations at once; build/cheats/lap1.txt has the verdicts
cd "$(dirname "$0")/../../.."; S=sim/pocket_ds/cheats/run_all.sh; O=build/cheats; mkdir -p $O; export SIM_CFLAGS="-O2 -march=native"; rm -f $O/lap1.txt
bash $S build 1 > $O/build1.log 2>&1 || { tail -5 $O/build1.log; exit 1; }; date
bash $S run restart & r=$!; bash $S run off1 & o=$!
bash $S build 0 > $O/build0.log 2>&1 || { tail -5 $O/build0.log; exit 1; }; date
wait $o; bash $S run base & b=$!; wait $b
{ cmp $O/off1.pc $O/base.pc && echo "ARM9: CHEATS 1 with nothing loaded = CHEATS 0, $(wc -l < $O/base.pc) lines"
f() { grep "^\[.*video frame" $O/$1.log; }; [ "$(f base | wc -l)" -gt 10 ] && diff <(f off1) <(f base) > /dev/null && echo "both CPUs' instructions and PCs at each of $(f base | wc -l) frames the same"; } 2>&1 | tee $O/lap1.txt
wait $r; for n in restart off1 base; do echo "== $n"; grep "CHEATS on\|RESTART\|^PASS\|^FAIL\|^result\|FATAL\|rror" $O/$n.log | cut -c1-160 | tail -12; done | tee -a $O/lap1.txt; date
