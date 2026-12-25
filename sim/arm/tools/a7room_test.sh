#!/usr/bin/env bash
# arm7_ds LOGA and LAR (cpu_domain A7_CUT 32 and 64, docs/results/room-a7alf-20261224) in clock-exact lockstep with REF (the source before
# them), and with bugs planted that must be caught: each a sed expression on the new side (a7lock_test.sh MUT_SED).
#   [CYCLES=2000000] [SEEDS="1 2 3 4"] [ONLY="names"] a7room_test.sh [REF]
# The runs with both cuts must also have seen every kind of load, SWP and data processing (tb_a7lock.sv counts them). One build, then its
# runs, at a time. The last line is ALL AS EXPECTED or WRONG.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../../.." && pwd)
ref=${1:-d502a46d0}; cycles=${CYCLES:-2000000}; seeds=${SEEDS:-1 2 3 4}
card="-DA7_ROOM -DA7_RHW -GMULH=1 -GTMX=1"; both="$card -GLOGA=1 -GLAR=1"
variants() { cat <<'V'
off|pass|-DA7_ROOM|
off_card|pass|CARD|
loga|pass|CARD -GLOGA=1|
lar|pass|CARD -GLAR=1|
both|pass|BOTH|
both_thumb|pass|BOTH +thumb|
sign_always|fail|BOTH|s/lsn <= msg \&\& d_rdata/lsn <= d_rdata/
orr_as_eor|fail|BOTH|s/4'hC: fsel = 2'd2;/4'hC: fsel = 2'd3;/
bic_adds|fail|BOTH|s/4'h0, 4'h8, 4'hE: fsel = 2'd1;/4'h0, 4'h8: fsel = 2'd1;/
bic_not_turned|fail|BOTH|s/if (ins\[24:22\] == 3'b111) invb = 1'b1;/if (ins[24:21] == 4'hF) invb = 1'b1;/
mov_adds_rn|fail|BOTH|s/(k == K_DP && ins\[24:23\] == 2'b11 && ins\[21\]) || ld1;/ld1;/
logic_and_sum|fail|BOTH|s/adq = fsel == 2'd0 ? adq : 32'h0;/adq = adq;/
turn_by_halves|fail|BOTH|s/rot\[4:3\] | rla;/rot[4:3] | {rla[1], 1'b0};/
sign_of_wrong_byte|fail|BOTH|s/d_rdata\[{addr\[1\], addr\[0\] || msz == MS_H,/d_rdata[{addr[1], msz == MS_H,/
odd_ldrsh_top|fail|BOTH|s/(msz == MS_H \&\& addr\[0\] \&\& !msg)/(msz == MS_H \&\& addr[0])/
odd_ldrh_byte1|fail|BOTH|s/(msz == MS_H \&\& !addr\[0\])}/msz == MS_H}/
load_adds_base|fail|BOTH|s/ \&\& ins\[21\]) || ld1; /  \&\& ins[21]); /
load_down_inverted|fail|BOTH|s/invb = !ins\[23\] \&\& !(LOGA \&\& ld1);/invb = !ins[23];/
load_down_carry|fail|BOTH|s/cin = !ins\[23\] \&\& !(LOGA \&\& ld1);/cin = !ins[23];/
swp_reads_rs|fail|BOTH|s/{4{LAR \&\& !d_ins\[26\]/{4{1'b0 \&\& !d_ins[26]/
swp_reads_rm|fail|BOTH|s/e_mem || (e_swp \&\& es == ES_SWPW \&\& d_ok) :/e_mem :/
turn_stays|fail|BOTH|s/ldl <= 1'b0; rla <= 2'd0; lsn/ldl <= 1'b0; lsn/
sign_stays|fail|BOTH|s/rla <= 2'd0; lsn <= 1'b0; kb/rla <= 2'd0; kb/
size_stays|fail|BOTH|s/lsn <= 1'b0; kb <= 3'b111; end/lsn <= 1'b0; end/
last_stays|fail|BOTH|s/begin ldl <= 1'b0; rla <= 2'd0;/begin rla <= 2'd0;/
r15_not_turned|fail|BOTH|s/((ld_pc_a \&\& ld_pc_w) || (LAR \&\& es == ES_LAST))/ld_pc_a/
r15_fetches_raw|fail|BOTH|s/(ld_pc_a \&\& ld_pc_w)/ld_pc_a/
r15_plus_8|fail|BOTH|s/ && (e_sr || ((e_mem || e_blk) \&\& !is_load));    \/\/ PC + 12 to index 15/ \&\& ((e_mem || e_blk) \&\& !is_load);/
not_turned|fail|BOTH|s/ || (LAR \&\& e_mem));$/);/
offset_again|fail|BOTH|s/s_imm_q <= 1'b0; if (!e_sr)/if (!e_sr)/
shift_again|fail|BOTH|s/if (!e_sr) s_pass_q <= 1'b1; //
not_written|fail|BOTH|s/ || (LAR \&\& e_mem \&\& is_load \&\& rd != 4'hF)) rf_we/) rf_we/
V
}
bad=0
while IFS='|' read -r n want gp mut; do
  [ -n "$n" ] || continue
  # (a sed expression with | in it: the fields after the third belong together)
  [ -z "${ONLY:-}" ] || [[ " $ONLY " == *" $n "* ]] || continue
  gp=${gp/CARD/$card}; gp=${gp/BOTH/$both}
  plus=""; [[ $gp == *" +thumb"* ]] && { plus=+thumb; gp=${gp/ +thumb/}; }
  if [ "$want" = pass ]; then s=$seeds; c=$cycles; else s=${seeds%% *}; c=$((cycles / 4)); fi
  out=$(A7PLUS="$plus" A7DEFS="$gp" bash "$here/a7lock_test.sh" "$ref" "$c" "$s" "$mut" 2>&1 </dev/null); rc=$?
  case $rc in 0) got=pass;; 1) got=fail;; *) got="not built (rc $rc)";; esac
  [ "$got" = "$want" ] && v=ok || { v=WRONG; bad=1; }
  echo "$v $n: $got (wanted $want)"
  if [ "$v" = WRONG ] || [ "$want" = pass ]; then echo "$out" | grep -E 'differences|states|DIFF|ref|%Error|TEST|changed' | cut -c1-260 | sed 's/^/    /'; else echo "$out" | grep -m1 -E 'DIFF|%Error' | cut -c1-150 | sed 's/^/    /'; fi
done < <(variants)
[ $bad = 0 ] && echo "ALL AS EXPECTED" || echo "WRONG"
exit $bad
