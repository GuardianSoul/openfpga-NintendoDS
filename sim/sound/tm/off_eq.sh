#!/usr/bin/env bash
# off_eq.sh OLD.sv NEW.sv [TM] [HOLD_DS CAP_DS BUSY_RAM PAN_W0 = 1 1 1 1]: the two engines proven equal at the same TM (XG='-GNM=1 ...': more of its settings) (yosys: every register's and output's next value, the
# RAMs as boxes that must get the same inputs). For "a new bit off is the engine before it"
set -uo pipefail
cd "$(dirname "$0")/../../.."; w=$(mktemp -d); tm=${3:-7}; Y=${YOSYS:-build/tools/oss-cad-suite/bin/yosys}
sed 's/\$error(/$display(/' "$1" > $w/o.sv; sed 's/\$error(/$display(/' "$2" > $w/n.sv
python3 -I - rtl/sound/sound_ram.sv $w/bb.sv <<'P'
import re, sys
s = open(sys.argv[1]).read()
open(sys.argv[2], 'w').write('\n'.join('(* blackbox *) ' + m.group(0) + 'endmodule\n' for m in re.finditer(r'^module\b.*?\);\n', s, re.S | re.M)))
P
A="--keep-hierarchy --allow-use-before-declare --top sound -GTM=$tm -GHOLD_DS=${4:-1} -GCAP_DS=${5:-1} -GBUSY_RAM=${6:-1} -GPAN_W0=${7:-1} ${XG:-} rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv $w/bb.sv"
$Y -m slang -p "read_slang $A $w/o.sv; proc; delete */t:\$print */t:\$check; flatten; rename sound gold; design -stash g; read_slang $A $w/n.sv; proc; delete */t:\$print */t:\$check; flatten; rename sound gate; design -copy-from g -as gold gold; equiv_make gold gate e; hierarchy -top e; opt -full; equiv_struct; equiv_simple -undef; equiv_status -assert" > $w/log 2>&1; r=$?
grep -E "Of those|Unproven|ERROR" $w/log | sort -u; rm -rf $w; [ $r = 0 ] && echo "TM $tm: EQUAL" || { echo "TM $tm: NOT PROVEN EQUAL"; exit 1; }
