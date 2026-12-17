#!/usr/bin/env python3
"""check_scaledoff.py DIR: scaledoff v1 (sw/hwref/scaledoff) completeness and its answer.
Every case must be present (a case started before a hang and never done is reported missing, exit 1). Then, per
pair, the dependent body's cycles minus the independent one's: +1.00 means the ARM9 waits a cycle when that address
operand was written by the instruction right before (the core's ARM9 slack family B may then take that cycle)."""
import csv, sys, os
CASES = ["alu2_calibration", "ldr_lsl2_offset_dep", "ldr_lsl2_offset_indep", "ldr_lsr1_offset_dep",
         "ldr_lsr1_offset_indep", "ldr_reg_offset_dep", "ldr_reg_offset_indep", "ldr_lsl2_base_dep",
         "ldr_lsl2_base_indep", "ldr_imm_base_dep", "ldr_imm_base_indep", "ldr_lsl2_offset_dist2",
         "ldr_lsl2_offset_dist2_indep", "str_lsl2_offset_dep", "str_lsl2_offset_indep", "ldr_lsl2_offset_loaded",
         "ldr_lsl2_offset_loaded_indep"]
d = sys.argv[1]
rows = {r["case"]: r for r in csv.DictReader(open(os.path.join(d, "scaledoff.csv")))}
missing = [c for c in CASES if c not in rows]
for c in missing: print("MISSING", c)
cyc = {c: int(r["cyc_per_body_x100"]) / 100 for c, r in rows.items()}
for c in CASES:
    if c in cyc: print(f"{c:32s} {cyc[c]:6.2f}")
print("dependent - independent (ARM9 cycles):")
for base in ["ldr_lsl2_offset", "ldr_lsr1_offset", "ldr_reg_offset", "ldr_lsl2_base", "ldr_imm_base",
             "ldr_lsl2_offset_dist2", "str_lsl2_offset", "ldr_lsl2_offset_loaded"]:
    a, b = (base + ("" if base.endswith("dist2") or base.endswith("loaded") else "_dep")), base + "_indep"
    if a in cyc and b in cyc: print(f"  {base:28s} {cyc[a] - cyc[b]:+.2f}")
sys.exit(1 if missing else 0)
