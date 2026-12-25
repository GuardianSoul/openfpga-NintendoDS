#!/usr/bin/env bash
# arm7_ds in clock-exact lockstep with an earlier revision on hashed code (sim/arm/tb_a7lock.sv).
#   a7lock_test.sh REF [cycles] [seeds] [MUT_SED]   MUT_SED: a sed expression planted in the new side, which must fail
#   THUMB_REF=1: the reference runs REF's arm_thumb too (a Thumb decoder change)
#   A7PLUS: plusargs for the bench (+run1: run held high; +lost: count the new core's lost data answers, the verdict)
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
ref=${1:?REF} cycles=${2:-2000000} seeds=${3:-"1 2 3"} mut=${4:-}
verilator=${VERILATOR:-build/tools/oss-cad-suite/bin/verilator}
d=$root/build/a7lock/${mut:+mut}obj; mkdir -p "$d"; rm -rf "$d"/*
git -C "$root" show "$ref:rtl/arm/arm7_ds.sv" | sed "s/^module arm7_ds /module arm7_ref /; /for (int i = 0; i < 5; i++) spsr\[i\] <= 13'h0;/d" > "$d/arm7_ref.sv"
cp "$root/rtl/arm/arm7_ds.sv" "$d/arm7_new.sv"
# THUMB_REF=1: the reference also takes REF's arm_thumb (as arm_thumb_ref), for a change in the shared Thumb decoder
thumb_ref=
if [ -n "${THUMB_REF:-}" ]; then
  git -C "$root" show "$ref:rtl/arm/arm_thumb.sv" | sed "s/^module arm_thumb\b/module arm_thumb_ref/" > "$d/arm_thumb_ref.sv"
  sed -i "s/^\(\s*\)arm_thumb u_thumb/\1arm_thumb_ref u_thumb/" "$d/arm7_ref.sv"
  grep -q "arm_thumb_ref u_thumb" "$d/arm7_ref.sv" || { echo "THUMB_REF: no arm_thumb instance in the reference"; exit 3; }
  thumb_ref="$d/arm_thumb_ref.sv"
fi
[ -z "$mut" ] || { sed -i "$mut" "$d/arm7_new.sv"; cmp -s "$d/arm7_new.sv" "$root/rtl/arm/arm7_ds.sv" && { echo "mutation changed nothing"; exit 2; }; }
"$verilator" --binary --timing -O3 -j 8 -Wno-fatal -DSYNTHESIS --x-initial 0 --x-assign 0 --top-module tb_a7lock --Mdir "$d" \
  ${A7DEFS:-} -o Vlock "$root/rtl/arm/arm_pkg.sv" "$root/rtl/arm/arm_thumb.sv" $thumb_ref "$d/arm7_ref.sv" "$d/arm7_new.sv" "$root/sim/arm/tb_a7lock.sv" >"$d/build.log" 2>&1 || { tail -20 "$d/build.log"; exit 3; }
rc=0
for s in $seeds; do "$d/Vlock" +seed=$s +cycles=$cycles ${A7PLUS:-} | grep -E 'DIFF|ref |new |states|cycles|lost|long|HOLD|holds|TEST|%Error' | cut -c1-200 || true; done | tee "$d/out.txt"
grep -q 'TEST FAILED' "$d/out.txt" && rc=1
[ "$(grep -c 'TEST PASSED' "$d/out.txt")" = "$(wc -w <<<"$seeds")" ] || rc=1     # (a run that stopped on a $error prints no verdict)
exit $rc
