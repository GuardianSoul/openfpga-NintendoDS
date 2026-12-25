#!/bin/bash
# sim/ds/disp_hza_eq.sh OLD_REF [MUTANT]   nds_disp's copy of hurry2d for the block arbiter (hurry2d_a): with it in hurry2d's place
# nds_disp is OLD_REF's, by induction (Yosys), at HURRY_AT 1 (the card) and 2800; and so it is with hurry2d itself.
# gpu2d and nds_disp_refs are cut out: their inputs are compared, their outputs free (both files are the same in both versions).
# DISP_HZA_MUT (the copy without the busy test) must leave unproven cells.
set -uo pipefail; cd "$(dirname "$0")/../.."
Y=build/tools/oss-cad-suite/bin/yosys; ref=$1; mut=${2:-}; O=build/hz/eq$mut; mkdir -p "$O"
F="rtl/gpu2d/gpu2d_pkg.sv rtl/ds/nds_ram.sv rtl/gpu2d/gpu2d_ram.sv rtl/gpu2d/gpu2d_cache.sv rtl/gpu2d/gpu2d_bg.sv rtl/gpu2d/gpu2d_obj.sv rtl/gpu2d/gpu2d.sv rtl/ds/nds_disp_refs.sv rtl/ds/nds_disp.sv"
old=; new=; for f in $F; do b=$(basename $f); git show "$ref:$f" | sed 's/\$error(/$display(/; s/\$fatal(1, /$display(/' > "$O/old_$b"; sed 's/\$error(/$display(/; s/\$fatal(1, /$display(/' "$f" > "$O/new_$b"; old+=" $O/old_$b"; new+=" $O/new_$b"; done
for h in 1 2800; do for port in hurry2d hurry2d_a; do
  sl="read_slang -DSYNTHESIS --top nds_disp -G HURRY_AT=$h -G OAM_CPU=1 -G TEX_IDXW=6 -G WSPLIT=2 --allow-use-before-declare --blackboxed-module gpu2d --blackboxed-module nds_disp_refs"; n=$O/$h-$port
  pre="hierarchy -top nds_disp; proc; delete */t:\$print */t:\$check; flatten; opt -full; memory -nomap; memory_map; opt -full; async2sync; opt_clean -purge"
  if [ $port = hurry2d ]; then sw="delete -port gate/hurry2d_a"; else sw=$'delete -port gate/hurry2d\ncd gate\nrename hurry2d hurry2d_o\nrename hurry2d_a hurry2d\ncd ..'; fi
  cat > "$n.ys" <<X
plugin -i slang
$sl$old
$pre
expose -evert t:gpu2d t:nds_disp_refs
opt_clean -purge
rename nds_disp gold
design -stash gold
$sl ${mut:+-D$mut}$new
$pre
expose -evert t:gpu2d t:nds_disp_refs
opt_clean -purge
rename nds_disp gate
$sw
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
  timeout 900 nice -n 10 $Y -q -l "$n.log" "$n.ys" > "$n.out" 2>&1; echo "HURRY_AT $h, $port: rc $? $(grep -hE "Of those|ERROR|total of" "$n.log" "$n.out" | sort -u | head -3 | tr '\n' ' ')"
done; done
