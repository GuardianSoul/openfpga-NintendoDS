#!/bin/bash
# nds_top LDS (GL_CUT2 4): the boot loader without a count and a word of its own against the one before (REF, default the commit before LDS).
#   sim/ds/lds/run.sh [REF]        NEW and OLD may name two nds_top.sv files instead; three planted bugs must be caught
cd "$(dirname "$0")/../../.." || exit 1
export PATH=build/tools/oss-cad-suite/bin:$PATH
O=build/lds; mkdir -p $O; NEW=${NEW:-rtl/ds/nds_top.sv}
[ -n "$OLD" ] || { OLD=$O/old_top.sv; git show ${1:-6527bd883}:rtl/ds/nds_top.sv > $OLD || exit 1; }
python3 sim/ds/lds/mk.py $NEW $OLD > $O/ld.sv || exit 1
R=0
one() {                                            # name, what is expected, defines
    rm -rf $O/$1; verilator --binary --timing --assert -j 2 -O2 -Wno-fatal -Wno-lint --top-module tb --Mdir $O/$1 $3 rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv \
        rtl/ds/nds_ram.sv rtl/ds/nds_vram.sv $O/ld.sv sim/ds/lds/tb.sv > $O/$1.build 2>&1 || { echo "$1: BUILD FAILED"; grep -m 5 -A 3 "%Error" $O/$1.build; R=1; return; }
    $O/$1/Vtb +seed=${SEED:-1} > $O/$1.log 2>&1
    if grep -q "LDS PASS" $O/$1.log && ! grep -q "Error" $O/$1.log; then g=pass; else g=fail; fi
    echo "$1: $g ($([ $g = $2 ] && echo as expected || echo WRONG)) | $(grep -m 1 "clocks," $O/$1.log | cut -c1-150)$(grep -m 1 -E "differs|SRAM word|Error" $O/$1.log | cut -c1-110)"
    [ $g = $2 ] || R=1
}
one good pass ""
one bug_count_not_from_0 fail -DLDS_Z_MUT
one bug_other_word fail -DLDS_W_MUT
one bug_no_reset fail -DLDS_R_MUT
echo "lds: $([ $R = 0 ] && echo PASS || echo FAIL)"; exit $R
