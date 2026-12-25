#!/bin/bash
# ss_cheat_test.sh [BASE]: tb_ss_cheat.sv with nds_ss as it is, then with planted bugs, each of which must fail
cd "$(dirname "$0")/../../.."; B=build/ss_cheat; mkdir -p $B; export PATH=build/tools/oss-cad-suite/bin:$PATH
git show ${1:-5ba944fd3}:rtl/pocket/nds_ss.sv | sed 's/^module nds_ss/module old_ss/' > $B/old_ss.sv
one() {  # NAME SED
  mkdir -p $B/$1; sed "$2" rtl/pocket/nds_ss.sv > $B/$1/nds_ss.sv
  if [ $1 != good ] && cmp -s $B/$1/nds_ss.sv rtl/pocket/nds_ss.sv; then echo "$1: the planted bug changes nothing"; return 1; fi
  iverilog -g2012 -o $B/$1/tb sim/pocket_ds/cheats/tb_ss_cheat.sv rtl/pocket/nds_cdc.sv $B/$1/nds_ss.sv $B/old_ss.sv > $B/$1/log 2>&1 || { echo "$1: build failed"; tail -5 $B/$1/log; return 1; }
  if nice -n 10 vvp $B/$1/tb > $B/$1/out && grep -qE "^(PASS|FAIL)" $B/$1/out; then r=$(grep -oE "^(PASS|FAIL)" $B/$1/out); else echo "$1: the bench did not finish"; return 1; fi
  if [ $1 = good ]; then grep -E "^(PASS|FAIL)" $B/$1/out; [ $r = PASS ]; else echo "planted bug $1: $([ $r = FAIL ] && echo caught || echo MISSED) ($(grep -m1 -oE "CHEATS [01]|ctrap|too little" $B/$1/out))"; [ $r = FAIL ]; fi
}
export -f one; export B
printf '%s\n' "good " "asleep-too s/ \&\& vbl \&\& !slp/ \&\& vbl/" "after-the-switch-off s/ \&\& !slp \&\& !off/ \&\& !slp/" "always-on s/con \&\& chen/chen/" "setting-ignored s/con \&\& chen/con/" "setting-cuts-a-trap s/(ctrap || con/(ctrap \&\& chen || con/" "size-changes s/io_be\[3\] \&\& !ch/io_be[3]/" \
  "never-taken s/ \&\& !ch \&\& !rst/ \&\& !rst/" "reset-turns-off s/if (ch) con <= 1'b1;/con <= (con || ch) \&\& !rst;/" "without-the-switch s/CHEATS != 0 \&\& sel/sel/" |
  xargs -P 3 -d '\n' -I{} bash -c 'l="{}"; one "${l%% *}" "${l#* }"' || exit 1
