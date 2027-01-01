#!/bin/bash
# nds_disp_ram as Quartus gets it (altsyncram, "OLD_DATA" by name) against the array the simulation uses, on Quartus's own memory model: random writes by byte lanes and
# reads, half of them of the word being written, the read enable off now and then. The planted fault ("DONT_CARE", what Quartus chose by itself in fit #4704) must show.
# disp_ram_old.sh [OUT_DIR]; MF = altera_mf.v
set -uo pipefail; cd "$(dirname "$0")/../.."; B=${1:-build/disp-ram-old}; mkdir -p "$B"; MF=${MF:-$HOME/altera/25.1std/quartus/eda/sim_lib/altera_mf.v}; bad=0
export PATH=build/tools/oss-cad-suite/bin:$PATH
sed -n '/^module nds_disp_ram/,/^endmodule/p' rtl/ds/nds_disp.sv > "$B/m.sv"; [ -s "$B/m.sv" ] || { echo "no module"; exit 1; }
sed '/^`ifdef ALTERA/,/^`else/d; /^`endif/d' "$B/m.sv" > "$B/array.sv"
sed 's/^module nds_disp_ram/module named_ram/; /^`ifdef ALTERA/d; /^`else/,/^`endif/d' "$B/m.sv" > "$B/named.sv"
grep -q OLD_DATA "$B/named.sv" && ! grep -q altsyncram "$B/array.sv" || { echo "the two halves are not as expected"; exit 1; }
sed 's/"OLD_DATA"/"DONT_CARE"/' "$B/named.sv" > "$B/named_bug.sv"
cat > "$B/tb.sv" <<'V'
`timescale 1ns/1ps
module tb;
  logic clk = 0, re; logic [3:0] we; logic [5:0] wa, ra; logic [31:0] wd, a, b; int bad = 0, same = 0, seen = 0;
  nds_disp_ram #(.AW(6)) g (.clk, .we, .wa, .wd, .re, .ra, .q(a)); named_ram #(.AW(6)) n (.clk, .we, .wa, .wd, .re, .ra, .q(b));
  initial begin
    for (int i = 0; i < 40064; i++) begin
      we = i < 64 ? 4'hF : $urandom; wa = i < 64 ? i : $urandom; wd = $urandom; re = i >= 64 && ($urandom & 7) != 0; ra = $urandom & 1 ? wa : $urandom;
      if (re && we != 0 && ra == wa) same++;
      #5 clk = 1; #5 clk = 0;
      if (i > 70) begin seen++; if (a !== b) bad++; end
    end
    $display("%0d reads compared, %0d of a word being written, %0d differ", seen, same, bad); $finish;
  end
endmodule
V
for v in named named_bug; do
  iverilog -g2012 -o "$B/$v.vvp" -s tb "$B/tb.sv" "$B/array.sv" "$B/$v.sv" "$MF" > "$B/$v.log" 2>&1 || { grep -m3 -i error "$B/$v.log"; echo "BUILD FAILED: $v"; exit 1; }
  r=$(vvp -n "$B/$v.vvp" 2>&1 | grep "reads compared"); d=$(sed -n 's/.*, \([0-9]*\) differ/\1/p' <<< "$r")
  if [ $v = named ]; then [ "$d" = 0 ] && echo "ok   as built: $r" || { echo "BAD  as built: ${r:-no result}"; bad=1; }
  else [ "${d:-0}" -gt 0 ] && echo "ok   planted \"DONT_CARE\": $r" || { echo "BAD  the planted fault doesn't show: ${r:-no result}"; bad=1; }; fi
done
[ $bad = 0 ] && echo "DISP_RAM_OLD PASS" || { echo "DISP_RAM_OLD FAIL"; exit 1; }
