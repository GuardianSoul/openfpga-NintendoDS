#!/usr/bin/env bash
# The ARM7's exact area cuts (cpu_domain A7_CUT, docs/results/arm7-cuts-20261223): each one switched on, in clock-exact
# lockstep with REF (the source before them), and with a fault planted that must be caught.
#   [CYCLES=2000000] [SEEDS="1 2 3"] [ONLY="names"] a7cuts_test.sh [REF]
# load_drop: LDH with a core that drops refused loads, which it is not made for: its own check must stop the run.
# One build, then its runs, at a time. p: the ARM7 port (tb_p7lock, the card's settings). c: the core (tb_a7lock).
# pass / fail: what the variant must do. A planted fault runs one seed. The verdict line is ALL AS EXPECTED or WRONG
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../../.." && pwd)
ref=${1:-5684fb540}; cycles=${CYCLES:-2000000}; seeds=${SEEDS:-1 2 3}
export VERILATOR=${VERILATOR:-$root/tools/verilator-locked}
C="-GIL=9 -GDL=7 -GTPUMP=1 -GIW=4 -GXB=1 -GER=1 -GERD=1 -GHS=1 -GDW=2 -GDPK=1 -GITD=1 -GPH0=1"
SR="-GSR=1 -GLOCK=0"             # no reference: the real arbiter and SRAM, others' writes and reads, every word checked
variants() { cat <<V
off|p|pass|$C||+tdchk
tag|p|pass|$C -GTDROP=1||
tag_sr|p|pass|$C $SR -GTDROP=1||+othr=64
tag_valid|p|fail|$C -GTDROP=1|+define+LCACHE_TDW_MUT|
tag_snap|p|fail|$C -GTDROP=1|+define+A7P_TDSN_MUT|
mul|c|pass|-GMULH=1||
mul_carry|c|fail|-GMULH=1|+define+A7_MULC_MUT|
mul_sign|c|fail|-GMULH=1|+define+A7_MULS_MUT|
load|p|pass|$C -GLDH=1||+nodrop
load_sr|p|pass|$C $SR -GLDH=1||+nodrop +othr=64
load_drop|p|fail|$C -GLDH=1||
load_addr|p|fail|$C -GLDH=1|+define+A7P_LDHA_MUT|+nodrop
load_be|p|fail|$C -GLDH=1|+define+A7P_LDHB_MUT|+nodrop
hold|c|pass|||
hold_mut|c|fail||+define+A7_HOLD_MUT|
all|p|pass|$C -GTDROP=1 -GLDH=1||+nodrop
V
}
bad=0
while IFS='|' read -r n k want gp defs plus; do
  [ -z "${ONLY:-}" ] || [[ " $ONLY " == *" $n "* ]] || continue
  s=$seeds; [ "$want" = pass ] || s=${seeds%% *}
  if [ "$k" = p ]; then out=$(DEFS="$defs" PLUS="$plus" bash "$here/p7lock_test.sh" "$ref" "$cycles" "$s" "$gp" 2>&1 </dev/null); rc=$?
  else out=$(A7DEFS="$gp $defs" A7PLUS="$plus" bash "$here/a7lock_test.sh" "$ref" "$cycles" "$s" 2>&1 </dev/null); rc=$?; fi
  case $rc in 0) got=pass;; 1) got=fail;; *) got="not built (rc $rc)";; esac
  [ "$got" = "$want" ] && v=ok || { v=WRONG; bad=1; }
  echo "$v $n: $got (wanted $want)"; echo "$out" | grep -E 'differences|errors|long|HOLD|holds|%Error|TEST' | cut -c1-200 | sed 's/^/    /'
done < <(variants)
[ $bad = 0 ] && echo "ALL AS EXPECTED" || echo "WRONG"
exit $bad
