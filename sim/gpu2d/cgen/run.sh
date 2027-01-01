#!/bin/bash
# run.sh [BUILD]: gpu2d_cgen GLF (core_top_ds GL_CUT2 8) against the count it replaces, then the planted bug (a wrong tap), which must be found. iverilog, a second
cd "$(dirname "$0")/../../.." || exit 1; B=${1:-build/cgen}; mkdir -p "$B"
awk '/^module gpu2d_cgen/,/^endmodule/' rtl/gpu2d/gpu2d_cache.sv > "$B/cgen.sv"     # (iverilog can't read the rest of the file)
one() { iverilog -g2012 -o "$B/$1" $2 -s tb "$B/cgen.sv" sim/gpu2d/cgen/tb.sv && vvp -n "$B/$1" | tee "$B/$1.txt"; }
one good "" && /usr/bin/grep -q "CGEN PASS" "$B/good.txt" || { echo "RESULT FAIL"; exit 1; }
one mut -DGLF_TAP_MUT; /usr/bin/grep -q "CGEN FAIL" "$B/mut.txt" || { echo "the planted bug was not found: RESULT FAIL"; exit 1; }
echo "RESULT PASS, the planted bug found"
