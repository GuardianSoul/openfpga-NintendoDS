#!/usr/bin/env bash
# The ARM7 port's merging store buffer (nds_arm7_port SB, nds_fr_arb SNP) on tb_p7lock with this core's configuration
#   p7sb_test.sh build REF                      one Verilator build at a time (tools/verilator-locked)
#   p7sb_test.sh run [cycles] [seeds] [jobs]    ONLY="names": just these variants
# sb2b: the entries' four byte lanes in one block with byte enables (SF_M10K 2), the bytes' marks beside them (proof against the block before: sim/ds/room2_sb.py; m_old, m_two; its ARM7_SBGO_MUT sends bytes twice, which only the proof sees), LDH and IVH (sim/ds/room2_eq.py p7). lock: SB 0 clock for clock as REF's port. base: SB 0, the scoreboard on the real arbiter and nds_sram. sb4, sb2. m_*: planted faults, which must fail
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd); D=${OUT:-$root/build/p7sb}; mkdir -p "$D"
C="-GIL=9 -GDL=7 -GTPUMP=1 -GIW=4 -GXB=1 -GER=1 -GERD=1 -GHS=1 -GDW=2 -GDPK=1 -GITD=1 -GPH0=1 -GTDROP=1"; S="$C -GSR=1 -GLOCK=0 -GAFREE=1 -GHNQ=1"
variants() { cat <<V
lock|$C|
base|$S|
sb4|$S -GSB=4|
sb2|$S -GSB=2|
sb2b|$S -GSB=2 -GSF_M10K=2 -GLDH=1 -GIVH=1|
m_lane|$S -GSB=2 -GSF_M10K=2|ARM7_SBLANE_MUT
m_old|$S -GSB=2 -GSF_M10K=2|ARM7_SBOLD_MUT
m_two|$S -GSB=2 -GSF_M10K=2|ARM7_SBTWO_MUT
m_new|$S -GSB=2 -GSF_M10K=2 -GLDH=1 -GIVH=1|RAM_BE9_NEW_MUT
m_ivh|$S -GSB=2 -GSF_M10K=2 -GLDH=1 -GIVH=1|A7P_IVH_MUT
m_sbm|$S -GSB=4|A7P_SBM_MUT
m_sbo|$S -GSB=4|A7P_SBO_MUT
m_sbf|$S -GSB=4|A7P_SBF_MUT
m_sbc|$S -GSB=4|A7P_SBC_MUT
m_dxfl|$S -GSB=4|A7P_DXFL_MUT
V
}
sel() { while IFS='|' read -r n g d; do [ -z "${ONLY:-}" ] || [[ " $ONLY " == *" $n "* ]] || continue; echo "$n|$g|$d"; done < <(variants); }
case ${1:?build or run} in
build)
  git -C "$root" show "${2:?REF}:rtl/ds/nds_arm7_port.sv" | sed -e "s/^module nds_arm7_port #/module nds_arm7_port_ref #/" -e "s/\bnds_lcache #/nds_lcache_ref #/g" -e "s/\bnds_tdp40\b/nds_tdp40_ref/g" > "$D/p7_ref.sv"
  git -C "$root" show "$2:rtl/ds/nds_lcache.sv" | sed "s/^module nds_lcache\b/module nds_lcache_ref/" > "$D/lcache_ref.sv"
  while IFS='|' read -r n g d; do
    rm -rf "${D:?}/$n"
    nice -n 10 "${VERILATOR:-$root/tools/verilator-locked}" --binary -O3 -j 8 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -DSYNTHESIS ${d:+-D$d} --x-initial 0 --x-assign 0 \
      --top-module tb_p7lock $g --Mdir "$D/$n" -o Vp7 "$root"/rtl/pocket/nds_sram.sv "$root"/rtl/ds/nds_{fr_arb,lcache,ram}.sv "$D/lcache_ref.sv" \
      "$root"/rtl/gpu2d/gpu2d_ram.sv "$root"/rtl/gpu3d/gpu3d_ram.sv "$D/p7_ref.sv" "$root/rtl/ds/nds_arm7_port.sv" "$root/sim/arm/tb_p7lock.sv" \
      > "$D/$n.build.log" 2>&1 </dev/null && echo "built $n" || { echo "BUILD FAILED $n"; grep -m5 -E '%Error' "$D/$n.build.log"; exit 3; }
  done < <(sel) ;;
run)
  cyc=${2:-1000000}; seeds=${3:-"1 2 3"}; jobs=${4:-2}
  T=("" "+othr=256" "+smc=30" "+stm=12" "+stm=12 +othr=256" "+hot=1" "+hot=1 +othr=256 +smc=30" "+hot=1 +race=1" "+hot=1 +race=1 +othr=100 +smc=30" "+hot=1 +race=1 +stm=12" "+hot=1 +race=1 +stm=12 +othr=256 +smc=10")
  # (no +spur: TDROP rules out a check in the clock a data fill of its set ends, and stray ones do not keep to that)
  sel | while IFS='|' read -r n g d; do ss=$seeds; [ -z "$d" ] || ss=${seeds%% *}
    for s in $ss; do for p in "${T[@]}"; do [[ "$n $p" != lock*+hot* ]] || continue; echo "$n|$s|$p"; done; done; done |
  nice -n 10 xargs -d '\n' -P "$jobs" -I{} bash -c 'IFS="|" read -r n s p <<< "{}"; o=$("'"$D"'/$n/Vp7" +seed=$s +cycles='"$cyc"' +nodrop $p 2>&1 || true)
    printf "%s seed %s %s: %s | %s | %s | %s\n" "$n" "$s" "$p" "$(grep -oE "TEST (PASSED|FAILED)" <<< "$o" | tail -1 || true)" "$(grep -oE "others. wait.*" <<< "$o" || true)" "$(grep -oE "refused:.*clocks" <<< "$o" || true)" "$(grep -m1 -oE "ERROR.*|%Error.*|DIFF at.*" <<< "$o" | cut -c1-150 || true)"' | sort | tee "$D/out.txt"
  bad=$(grep -v '^m_' "$D/out.txt" | grep -vc PASSED || true)
  for m in $(sel | cut -d'|' -f1 | grep '^m_' || true); do grep "^$m " "$D/out.txt" | grep -qvE 'PASSED' && echo "$m: caught ($(grep "^$m " "$D/out.txt" | grep -vc PASSED) runs)" || { echo "$m: NOT caught"; bad=$((bad + 1)); }; done
  [ "$bad" = 0 ] && echo "p7sb: PASS" || { echo "p7sb: FAIL ($bad)"; exit 1; } ;;
esac
