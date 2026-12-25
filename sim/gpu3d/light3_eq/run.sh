#!/bin/bash
# sim/gpu3d/light3_eq/run.sh BUILD [CLOCKS]: gpu3d_gxlight3 against REF's (default cccdb7950, before the shared colour adder), clock for
# clock at every output, on random traffic the front can send (tb.sv), with the front's materials (LST 1) and with the microcode's
# words (LST 0); then each planted bug (GXL3_*_MUT), which has to be seen (not GXL3_COOL_MUT: no colour can follow that soon). One Verilator build at a time (tools/verilator-locked).
cd "$(dirname "$0")/../../.." || exit 1
o=${1:?build folder}; n=${2:-3000000}; mkdir -p "$o"
git show "${REF:-cccdb7950}:rtl/gpu3d/gpu3d_gxlight.sv" | awk '/^module gpu3d_gxlight3 #/ {p = 1; sub("gpu3d_gxlight3", "gpu3d_gxlight3_old")} p {gsub("GXL3_", "OLD_"); print} /^endmodule/ {p = 0}' > "$o/old.sv"
grep -q "module gpu3d_gxlight3_old" "$o/old.sv" || { echo "no reference"; exit 1; }
dv=; grep -q "dv_ok" "$o/old.sv" && dv=-DREF_DV
rc=0
go() {  # NAME LST DEFINE CLOCKS
    tools/verilator-locked --binary --timing -j 4 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-lint -Wno-style ${3:+-D$3} $dv \
        -GLST=$2 --top-module tb -Mdir "$o/obj" --prefix Vtb rtl/gpu3d/gpu3d_ram.sv "$o/old.sv" rtl/gpu3d/gpu3d_gxlight.sv sim/gpu3d/light3_eq/tb.sv > "$o/build.log" 2>&1 ||
        { tail -20 "$o/build.log"; exit 1; }
    "$o/obj/Vtb" +cycles=$4 +verilator+error+limit+1000000 > "$o/$1.log" 2>&1
    r=$(grep -a "^LIGHT3" "$o/$1.log" || echo "LIGHT3 no result: $(tail -1 "$o/$1.log")")
    e=$(grep -ac '%Error' "$o/$1.log")
    if [ -z "$3" ]; then case "$r $e" in "LIGHT3 SAME"*" 0") ;; *) rc=1; r="FAIL $r" ;; esac
    else case "$r" in "LIGHT3 SAME"*) [ "$e" = 0 ] && { rc=1; r="NOT CAUGHT $r"; } || r="caught by its check ($e)" ;; *STUCK*) rc=1; r="FAIL $r" ;; *) r="caught: $r" ;; esac; fi
    echo "$1: $r; $e errors"
    rm -rf "$o/obj"
}
go front 1 "" "$n"
go words 0 "" "$n"
for x in ${MUTS:-PICK PWD Z VS NTL LI PX LVW FULL DVW DEN DD RC18}; do go "$x" 1 GXL3_${x}_MUT 400000; done
exit $rc
