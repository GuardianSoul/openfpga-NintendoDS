#!/usr/bin/env bash
# [BB="FILE..."] yosys_size.sh LABEL TOP "PARAMS" SRC... (BB: more modules taken out): an ESTIMATE of a module's logic without Quartus (yosys synth_intel_alm, Cyclone V, the RAM
# modules of rtl/sound/sound_ram.sv and rtl/sys/sys_ram.sv taken out, their pins made ports). Good for a difference between two versions; Quartus decides.
#   e.g. yosys_size.sh before sound "TM=63 BUSY_RAM=1" rtl/sound/sound.sv
set -uo pipefail
cd "$(dirname "$0")/../.."; l=$1 top=$2 par=$3; shift 3; w=$(mktemp -d); Y=${YOSYS:-build/tools/oss-cad-suite/bin/yosys}
python3 -I - $w/bb.sv rtl/sound/sound_ram.sv rtl/sys/sys_ram.sv ${BB:-} <<'P'
import re, sys
o = open(sys.argv[1], 'w')
for f in sys.argv[2:]:
    for m in re.finditer(r'^module\b.*?\);\n', open(f).read(), re.S | re.M): o.write('(* blackbox *) ' + m.group(0) + 'endmodule\n')
P
i=0; s=; for f in "$@"; do i=$((i+1)); sed 's/\$error(/$display(/' "$f" > $w/$i.sv; s="$s $w/$i.sv"; done
nice $Y -m slang -p "read_slang -D SYNTHESIS --keep-hierarchy --allow-use-before-declare --top $top $(for p in $par; do printf ' -G%s' $p; done) rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv $w/bb.sv $s; proc; delete */t:\$print */t:\$check; flatten; expose -evert; opt_clean; synth_intel_alm -family cyclonev -top $top; tee -o $w/stat stat" > $w/log 2>&1 || { echo "$l: yosys failed"; grep -m5 -iE "error" $w/log; rm -rf $w; exit 1; }
awk -v l="$l" '{ for (i = 1; i <= NF; i++) if ($i ~ /^MISTRAL_/) { n = $(i == 1 ? 2 : 1); c[$i] += n } } END { for (k in c) if (k ~ /ALUT_ARITH/) a += c[k]; else if (k ~ /ALUT|NOT/) u += c[k]; else if (k ~ /FF/) f += c[k]; printf "%-22s LUTs %5d  adder bits %4d  flip-flops %5d\n", l, u, a, f }' $w/stat
rm -rf $w
