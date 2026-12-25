# The double-pumped RAMs' phase by way of clk_2x's falling edge (PHN)

A RAM that runs on clk_2x (twice clk_sys, from the same PLL) needs to know which half of a clk_sys period it is in. A register on clk_sys
that changes at every edge tells it (`sys_phase` in `gpu3d_gxrf`, `tg` in `nds_lcache`), and clk_2x's registers took it at the very edge
at which it changes. They must still get the value before the change there, so the wire has to be longer than the distance between the two clock
trees: up to 0.45 ns in the fast corners, more with the router's margin. #4327 missed that by 0.485 ns and #4497 by 0.070 ns, each its
only hold miss; in the three fits looked at (#4490, #4497, #4498) the router had been asked for 3.5 to 3.7 ns of extra delay on that wire.

With `PHN = 1` (the default) a register on clk_2x's falling edge lies between them (`phase_n`, `tn`). It takes the phase 3.73 ns after the
change, and clk_2x's registers take it 3.73 ns later, at the next two rising edges. They get the same two values at the same edges, so no
output changes; nothing depends on the length of a wire any more. One register each.

`phn.sh [CLOCKS] [BASE]` runs the modules before the change (from git) and after it side by side (`tb_phn.sv`): the register file in its three
forms and the tag memory in three (the ARM7's data tags as in the release, a four-way one, the texture caches'), with random traffic from
three starting points, with the RAM models of the source and with Intel's own. Compared at the end of every quarter of a clk_sys period: all
outputs, the phase, the selects and the check's registers. Results, 2026-12-24:

| Run | |
|---|---|
| the source's RAM models, 3 x 100,000 clocks | the same |
| Intel's `altsyncram` model, 2 x 25,000 clocks | the same |
| planted bug: `phase_n` on the rising edge (`GX_RF_PHN_MUT`) | noticed |
| planted bug: `tn` on the rising edge (`LCACHE_PHN_MUT`) | noticed |
| clk_2x 1, 100, 500 or 3,000 ps later than clk_sys | the old way has a wrong phase at every other edge, the new one never |
| clk_2x 500 or 3,000 ps earlier | both right |

The phase has no input of its own, only the two clocks, so its values repeat every two clk_sys periods and these runs cover all of them.

`check.py` and `composition.py` are the older checks of the register file against Intel's RAM model.
