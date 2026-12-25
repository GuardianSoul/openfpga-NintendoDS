#!/bin/bash
# sim/gpu3d/gxeng_pfm_eq.sh OLD_REF [PFM [MUTANT]]   gpu3d_gxeng with PFM (default 1) is OLD_REF's, by induction (Yosys), at the card's
# parameters (candidate 4). Memories, control stores, multipliers, dividers and the lighting unit are cut out: their inputs are compared,
# their outputs free (the files are the same in both versions). GXENG_PFM_MUT must leave unproven cells.
set -uo pipefail; cd "$(dirname "$0")/../.."
Y=build/tools/oss-cad-suite/bin/yosys; ref=$1; pfm=${2:-1}; mut=${3:-}; O=build/pfm/eq$pfm$mut; mkdir -p "$O"
F="$(ls rtl/gpu3d/*pkg.sv) rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv $(ls rtl/gpu3d/*.sv | grep -E 'gpu3d_(gxeng|gxfin|gxvfin|gxsort|gxclip|gxcull|gxdiv|gxlight|ram|div4|gxrom\w*)\.sv')"
old=; new=; for f in $F; do b=$(basename $f); git show "$ref:$f" | sed 's/\$error(/$display(/; s/\$fatal(1, /$display(/' > "$O/old_$b"; sed 's/\$error(/$display(/; s/\$fatal(1, /$display(/' "$f" > "$O/new_$b"; old+=" $O/old_$b"; new+=" $O/new_$b"; done
cut=; for m in $(grep -hoE "^module gpu3d_(gxrom\w*|gxrf|gxlight\w*|gxlram|gxdiv\w*|lmac2?|ram|ram_re|lram|gxf_ram|gxf_mul|tdp\w*)" $F | awk '{print $2}' | sort -u); do cut+=" $m $m\$*"; done     # (each instance a module of its own, cut at its own widths)
G="-G EAW=10 -G RF_PUMP=1 -G RF_W2=1 -G USORT=1 -G LUNIT=1 -G VFIN=2 -G FF=1 -G FF_VTX=1 -G FF_TC1=1 -G FU_ZSH=1 -G FU_BG=1 -G MS=1 -G PU_CM=1 -G BEGF=1 -G EPV=1 -G FBS=1 -G LFU=1 -G FDIV=1 -G MXF=1 -G BEGS=1 -G SPLIT=1 -G PAR=3"
sl="read_slang -DSYNTHESIS --top gpu3d_gxeng $G --allow-use-before-declare --keep-hierarchy"
pre="hierarchy -top gpu3d_gxeng; blackbox$cut; proc; delete */t:\$print */t:\$check; flatten; opt -full; memory -nomap; memory_map; opt -full; async2sync; opt_clean -purge; expose -evert t:gpu3d_*; opt_clean -purge"
cat > "$O/eq.ys" <<X
plugin -i slang
$sl$old
$pre
rename gpu3d_gxeng gold
design -stash gold
$sl -G PFM=$pfm ${mut:+-D$mut}$new
$pre
rename gpu3d_gxeng gate
design -stash gate
design -copy-from gold -as gold gold
design -copy-from gate -as gate gate
equiv_make gold gate eq
hierarchy -top eq
opt_clean
equiv_struct
equiv_simple -undef
equiv_induct -undef
equiv_status
X
timeout 1800 nice -n 10 $Y -q -l "$O/eq.log" "$O/eq.ys" > "$O/eq.out" 2>&1; echo "gpu3d_gxeng PFM $pfm $mut: rc $? $(grep -hE "Of those|ERROR|total of [0-9]+ unproven" "$O/eq.log" "$O/eq.out" | sort -u | head -3 | tr '\n' ' ')"
