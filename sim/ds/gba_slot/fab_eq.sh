#!/usr/bin/env bash
# nds_fabric with GBA_SLOT=1 and the slot empty (gb_on 0) against nds_fabric at REF (default 86b88807a, before the
# GBA slot), every output every cycle, every input random (sim/ds/fab_dsrc_eq's bench; the slot's inputs random too).
# GB_ON_MUT (the mutant: gb_on tied to 1, the slot on with no file) must differ.
#   sim/ds/gba_slot/fab_eq.sh [REF] [cycles]
set -euo pipefail
cd "$(dirname "$0")/../../.."
PATH=${TOOLS:-build/tools/oss-cad-suite/bin}:$PATH
ref=${1:-86b88807a}; ncyc=${2:-300000}
out=build/gba_fab_eq; rm -rf "$out"; mkdir -p "$out"
git show "$ref:rtl/ds/nds_fabric.sv" | sed 's/^module nds_fabric /module nds_fabric_ref /' > "$out/nds_fabric_ref.sv"
grep -q "module nds_fabric_ref" "$out/nds_fabric_ref.sv"
python3 - "$out/tb.sv" <<'PY'
import sys
t = open('sim/ds/fab_dsrc_eq/tb.sv').read()
t = t.replace('module tb_fab_dsrc_eq', 'module tb_fab_gba_eq')
t = t.replace('.DMA_PMM(36)) u_a (.clk, .rst, .wramcnt, .pb_busy, .dm_req, .dm_we, .dm_cpu, .dm_size32, .dm_addr, ',
              '.DMA_PMM(36)) u_a (.clk, .rst, .wramcnt, .pb_busy, .dm_req, .dm_we, .dm_cpu, .dm_size32, .dm_addr, .dm_src, ')
a = ') u_b ('
assert t.count(a) == 1
t = t.replace('.DMA_PMM(36)) u_b (', '.DMA_PMM(36), .GBA_SLOT(1)) u_b (.gb_on(gb_on), .gb_own7(gb_own7), .gb_req(), .gb_addr(), '
              '.gb_ack(gb_ack), .gb_dv(gb_dv), .gb_rom(gb_rom), .gb_rdata(gb_rdata), ')
d = '    integer cyc = 0'
t = t.replace(d, '''    logic gb_own7, gb_ack, gb_dv, gb_rom; logic [31:0] gb_rdata;
`ifdef GB_ON_MUT
    wire gb_on = 1'b1;
`else
    wire gb_on = 1'b0;
`endif
    always @(negedge clk) begin gb_own7 <= 1'($urandom); gb_ack <= 1'($urandom); gb_dv <= 1'($urandom); gb_rom <= 1'($urandom); gb_rdata <= $urandom; end
''' + d, 1)
t = t.replace('$display("fab_dsrc_eq:', '$display("fab_gba_eq:')
open(sys.argv[1], 'w').write(t)
PY
fail=0; caught=0
for m in "" GB_ON_MUT; do
  d=$out/obj${m:+_$m}; mkdir -p $d
  verilator --binary -j 8 -O2 -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-MULTIDRIVEN ${m:+-D$m} --top-module tb_fab_gba_eq \
     -GRA=1 -GB8=1 -Mdir $d rtl/gpu2d/gpu2d_pkg.sv rtl/gpu2d/gpu2d_ram.sv rtl/ds/nds_ram.sv rtl/ds/nds_fabric.sv "$out/nds_fabric_ref.sv" "$out/tb.sv" \
     > $d/verilator.log 2>&1 || { grep -E "%Error" $d/verilator.log | head -20; exit 1; }
  for s in 1 2 3; do
    r=$($d/Vtb_fab_gba_eq +cycles=$ncyc +seed=$s 2>&1 | grep -E "^fab_gba_eq|^PASS|^FAIL|^DIFF|ERROR" | head -3 | tr '\n' ' ' || true)
    echo "${m:-base} seed $s: $r"
    case "$r" in *PASS*) ;; *) if [ -n "$m" ]; then caught=1; else fail=1; fi ;; esac
  done
done
[ $caught = 1 ] && echo "GB_ON_MUT: caught" || { echo "GB_ON_MUT: NOT caught"; fail=1; }
exit $fail
