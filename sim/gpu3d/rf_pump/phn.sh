#!/usr/bin/env bash
# phn.sh [CLOCKS] [BASE]: the double-pumped RAMs' phase by way of clk_2x's falling edge against the modules of commit BASE (tb_phn.sv).
# Each run with the RAM models of the source and with Intel's own altsyncram model (ALTERA_RESERVED_QIS), in Icarus Verilog.
set -u
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../../.." && pwd); clocks=${1:-200000}; base=${2:-d502a46d0e64f516bd861ae36f126e1e1cb86a91}
PATH=build/tools/oss-cad-suite/bin:$PATH; mf=${ALTERA_MF:-$HOME/altera/25.1std/quartus/eda/sim_lib/altera_mf.v}
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT; bad=0
mod() { awk -v m="$2" '$1 == "module" && $2 ~ "^" m "($|[ #(])" {on = 1} on {print} on && /^endmodule/ {exit}' "$1"; }
git -C "$root" show "$base:rtl/gpu3d/gpu3d_ram.sv" > "$tmp/ram_old.sv"; git -C "$root" show "$base:rtl/ds/nds_lcache.sv" > "$tmp/lc_old.sv"
{ mod "$tmp/ram_old.sv" gpu3d_gxrf | sed 's/^module gpu3d_gxrf /module gpu3d_gxrf_old /'; mod "$tmp/lc_old.sv" nds_lcache | sed 's/^module nds_lcache /module nds_lcache_old /'; } > "$tmp/old.sv"
{ mod "$root/rtl/gpu3d/gpu3d_ram.sv" gpu3d_gxrf; mod "$root/rtl/ds/nds_lcache.sv" nds_lcache; mod "$root/rtl/gpu3d/gpu3d_ram.sv" gpu3d_tdp2c; } > "$tmp/new.sv"
[ "$(grep -c '^module' "$tmp/old.sv")$(grep -c '^module' "$tmp/new.sv")" = 23 ] || { echo "modules not found"; exit 1; }
make() { iverilog -g2012 -s tb_phn -o "$tmp/$1" "${@:2}" "$tmp/old.sv" "$tmp/new.sv" "$here/tb_phn.sv" > "$tmp/$1.log" 2>&1 || { echo "FAIL $1 does not compile"; head -20 "$tmp/$1.log"; exit 1; }; }
want() { local r; r=$(sed -n 's/^RESULT *//p' <<< "$3"); if grep -q "$2" <<< "$r"; then echo "ok   $1: $r"; else echo "FAIL $1: ${r:-$(tail -2 <<< "$3")}"; bad=1; fi; }
make model; make vendor -DALTERA_RESERVED_QIS "$mf"
for q in 0 2 3; do want "the source's RAM models" "^SAME" "$(vvp "$tmp/model" +seed=$((q + 1)) +start=$q +clocks="$clocks")"; done
for q in 0 1; do want "Intel's RAM model" "^SAME" "$(vvp "$tmp/vendor" +seed=$((q + 11)) +start=$((2 * q)) +clocks=$((clocks / 4)))"; done
for m in GX_RF_PHN_MUT LCACHE_PHN_MUT; do make "$m" -D$m; want "planted bug $m" "^DIFFERENT" "$(vvp "$tmp/$m" +clocks=2000)"; done
# what it is for: the edges of the two clock trees do not come together
for s in -3000 -500 1 100 500 3000; do want "clk_2x $s ps later than clk" ", at 0 with the new" "$(vvp "$tmp/model" +skew=$s +clocks=500)"; done
[ $bad = 0 ] && echo "ALL AS EXPECTED"; exit $bad
