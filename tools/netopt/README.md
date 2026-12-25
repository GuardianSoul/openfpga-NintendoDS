# The netlist route (`tools/netopt`)

Seed letter `Z` in `scripts/build_ds.sh` (for example `SEED=3asRZ`). After the normal synthesis, the post-map
netlist is made smaller, the result is proven equivalent to what Quartus synthesized from the RTL, and Quartus
synthesizes the proven netlist in place of the RTL. The fit then runs as usual. The RTL is unchanged.

Measured (quartus_map "ALMs needed", 1asR): the NDSPlay061 card netlist goes from 17,886 to 17,643;
`docs/results/room-review-20261219/README.md` has the table and what is still open (no fit yet).

## What it does (`run.sh`, called by `build_ds.sh` after `quartus_map`)

1. `quartus_cdb --vqm` writes the post-map netlist (logic cells, registers, RAM, MLAB, DSP, I/O and PLL atoms).
2. Two passes, each of:
   - **merges** (`feq.py`, `feq4.py`, `merge.py`): nets that are the same function (or its complement) of the
     registers, RAM outputs and pins, found by simulation and proven with BDDs; every reader moves to the
     shallowest one and the duplicate logic goes. A candidate whose BDDs pass the node limit gets a second try
     over a cut a few levels below its nets, with the classes proven so far as variables (card: 20 more groups).
   - **don't-care simplification** (`mfs.py`): for each plain LUT cell, the input combinations that cannot occur
     (three levels of logic below it) or that no register, RAM, DSP or pin can tell (two levels above it, with
     register enables and clears) may change freely; inputs are dropped, and cells become wires or constants.
     Where no input can be dropped, the cell is re-expressed with one existing net of its window in place of a
     fanin whose own cell then goes, or in place of two fanins of a six-input cell (resubstitution). The new net
     is never deeper than the cell's deepest input was, so no path grows.

   Then once, **restructuring** (`restruct.py`): no don't-cares, every net that stays keeps its function.
   - *Absorb*: a plain cell that only plain cells read goes into each of its readers where that is cheaper in sum
     (the simplification leaves such cells behind when it drops inputs). No reader gets more than six inputs, and
     none gets deeper.
   - *Share*: a six-input cell that is `g(h(a, b), four others)` (or `g(h(a, b, c), the rest)`) where two or more
     cells have the same `h` of the same nets: `h` becomes one new cell (`netopt_h<n>`, in the first reader's
     entity) and each reader drops to five or four inputs. Synthesis minimizes cells, and a six-input cell is one
     cell but a whole ALM; two five-input cells and a shared two-input cell are three cells in one and a half.
     Only where `h` is ready no later than the reader's latest input, counted in levels of logic with a block
     RAM, MLAB or DSP output at three, two and four levels and a carry at a tenth: the reader's own output is
     then no later than before.
   - *Reuse*: the same, where another cell already computes that `h` (or its complement) of exactly those nets:
     the reader takes that cell's output in their place. No new cell, the same timing rule (card: 42 cells).
   Last, the **paths the timing analysis does not hold to one clock** (`settle.py`, `xrob.py`, `restore.py`): logic
   that must ignore a register that is still settling is checked for it, and rebuilt as the RTL synthesis had it
   where it no longer does (section below).
   And the **DSP blocks**, when the netlist has more DSP atoms than the chip has blocks (`macpair.py`, section below).
   At the very end, the **depth** (`deep.py`, section below): no path may go through far more logic than after the RTL
   synthesis. The proofs are about function; this is the one check that looks at time before a fit is spent.
3. `pllrtl.py` takes the PLL atoms out and instantiates the design's own `nds_pll_ds` and `mf_audio_pll` in the
   netlist, so the PLLs are elaborated from RTL exactly as in the normal flow (the fractional PLL's 32-bit
   division cannot be read back from a netlist: it would run at 61.9 instead of 67.03 MHz).
4. `vqmfix.py` repairs what `quartus_map` cannot read back from its own writer (MLAB and DSP port padding, names
   with a space, generate-array brackets inside a path) and **undriven pins**: the writer puts `assign PIN = vcc`
   for a pin left at `1'bz` in the RTL, which read back would be driven high. The normal flow builds such a pin
   as an open-drain output that never pulls; the normal flow's own log tells the two cases apart, and the
   undriven pins (36: cartridge banks 1-3, link port, `dbg_tx`, `user1`, `aux_scl`/`aux_sda`, `bist`,
   `vpll_feed`) are written the way the RTL has them: a `1'bz` assignment in a module below the top level
   (`netopt_hiz`, one instance per pin), which Quartus then builds exactly as in the normal flow. (The first
   version wrote an open-drain buffer primitive instead: electrically the same, but the fitter marks an output
   pin fed by one as "TRI Primitive", which fit #4242's pin comparison showed on four pins.)
   And **atom names**: the writer calls an instance `NAME~I` when a net, the atom's first output, has the atom's
   own name, and `quartus_map` takes the instance's name for the atom. A RAM block, MLAB cell, DDIO or DSP atom
   has registers of its own, which the timing analyzer names after the atom (`NAME~porta_address_reg0`): such an
   instance is written under the atom's name and the one net of that name as `NAME~OUT` (3,137 on the card), so
   that those registers keep the names the constraint files use (see step 8).
5. `project.py` makes the netlist the project's source, renames the same generate-array instances in the QSF and
   SDC, and re-issues by name the source-level assignments that still matter after synthesis (`srcasg.py`:
   register preservation, no merging, synchronizer marking; 132 on the card).
6. `quartus_map` runs again; `rtcheck.py` then reads back what Quartus holds and compares it with the proven
   netlist atom for atom. A port position an atom does not use may be tied off by `quartus_map` in three named
   ways, each the same function (a DSP atom's unconnected clocks and clear tied low, the enable of a clock that
   is not connected; a RAM block's second clock, tied low, left unconnected); anything else is a difference.
7. The pin view: Quartus's simulation-netlist writer (`quartus_eda`, in a copy of the project) shows every pin's
   buffer with what the netlist writer leaves out, open drain above all. `ioatoms.py` lists the 365 I/O atoms
   (type, parameters, each input a constant or a signal) once after the RTL synthesis and once after the
   netlist's; the two lists must be identical.
8. The constraints view (`sdcview.py`): the timing analyzer reads the SDC files on the post-map netlist once
   after the RTL synthesis and once after the netlist's, and lists every register and port it has by name
   (42,692 on the card: registers, the port registers of RAM, MLAB, DSP and DDIO atoms, pins) and every message
   of reading the constraints (their own counts, ignored filters, ignored constraints). The messages must be the
   same; no name may exist only in the netlist's view (but the two enable nodes of a DSP atom's unused clocks,
   22 on the card: unconnected after the RTL synthesis, tied off in a netlist that was read); a name only in the
   RTL's view must be a register the netlist no longer has. Every name filter of every constraint then matches
   the same objects in both flows, in the timing analysis and in the fitter.
   Why it is there: fit #4242 passed timing, and its reports matched the normal fit's, but its fit log shows
   seven of the constraint file's 66 fitter-only guides matching nothing or clearly less than in the normal fit
   (gx_fifo 0 -> 0 against 44 -> 177, p3m_rs 0 -> 0 against 80 -> 55, gx_dlu 0 -> 2 against 20 -> 2, gx_pkw
   44 -> 0 against 43 -> 19, gx_pu 24 -> 12 against 25 -> 132, the H2 hold margin 52 -> 0 against 51 -> 128 sound
   RAM registers, H5 32 -> 35 against 32 -> 64).
   In that build 95 of the 194 memories, 16 MLAB cells and 17 DDIO cells had read as `NAME~I`, so their port
   registers were `NAME~Iporta_...` and the guides' `*~porta_*` / `*~portb_*` did not match. Nothing the
   sign-off analysis uses was affected (the guides are inside the SDC's quartus_fit block; the sign-off
   constraints matched the same objects, and the post-fit count differences of the two fits equal the fitter's
   duplicate registers exactly). A fuller card might not close timing without its guides.

## What is proven, and how

- **Merges** (`seqeq.py`): every merged pair is proven equal with BDDs (over local cuts first, to the leaves
  otherwise); then every register's next-state function `ena ? (sclr ? 0 : sload ? asdata : d) : q` and every
  RAM, DSP, MLAB, pin and PLL input is the same function of the same cells in both netlists.
- **Restructuring** (`seqeq.py` again, the passes' result against the restructured netlist): a net with the same
  name in both netlists and other cells below it is first proven the same function over the nearest unchanged
  nets, shallow nets first, the nets proven before as variables (card: 2,958 nets, all proven, 3 s); what lies
  above is then the same cell for cell, and the registers' next-state functions and the RAM, DSP and pin inputs
  are compared as for the merges. Without that step the sound unit's and the ARM9's arithmetic above a changed
  cell is past the BDD limit (8 inputs left undecided, which fails the build). Where the nearest unchanged nets
  are not enough (a cell that now reads an existing cell is the same function only with that cell's own inputs
  in view), the nets one and then two levels below, in either netlist, are opened on both sides.
- **Simplification** (`replay.py`): the pass logs each step; the checker replays them on its own copy and
  proves each one: with the changed net cut loose as a free variable Z, wherever the old and the new function
  differ, no register next-state function and no net leaving the window depends on Z. At the end its copy must
  be the pass's result cell for cell. Registers that nothing reads any more are removed (nothing can tell).
- Both proofs hold **in every state**, reachable or not: no reset or reachability assumption is used. The cell
  and register semantics are the vendor's simulation models
  (`quartus/eda/sim_lib/cyclonev_atoms.v`, `altera_primitives.v`).
- **Read-back** (`rtcheck.py`): after the second synthesis, the netlist Quartus holds is written out again and
  compared with the proven one: every logic cell (the same functions of the same nets), register, RAM, MLAB, DSP
  and DDIO atom (same parameters and inputs), every pin, and the PLL atoms (same parameters and connections as in
  the normal flow). `quartus_map` tidies what it reads (folds constants, drops an output or a register that
  nothing can observe); the check works out the same on the proven netlist and accepts only that: on the card,
  6 logic cells and 2 registers with no path to any pin, RAM, DSP or other register. Nothing may be added, and an
  undriven pin must read back as it does in the normal flow (a plain constant assignment, no buffer primitive:
  the earlier open-drain form now fails this check with 37 differences). The pass never puts a constant on a
  register's data input, so no register is removed on a power-up assumption.
- **Mutants** (`mutants.py DIR`, on a run kept with `NETOPT_KEEP=1`): a cell inverted in the merged netlist
  (`seqeq.py`), a simplified cell inverted in the log and the result alike (`replay.py`), in the restructured
  netlist a cell that took in the cell below it inverted, a new shared cell inverted, one mask bit of a narrowed
  cell, a cell that reuses an existing one inverted and one input moved to another net (`seqeq.py`), and in the
  read-back a mask bit, a register's enable and a register's data input (`rtcheck.py`): 10 of 10 caught. By hand as well: a merged input with the wrong polarity,
  readers rewired to the wrong constant. One mutant the checker passes is not a miss: a single mask bit of the
  geometry engine's `Mux178~0` for an input combination the cells above it never let through (a simulation of the
  two registers behind it to the leaves, with that combination forced, shows no difference in 1.3 million
  patterns; the neighboring bit shows 8,784). The mutant script therefore inverts the whole cell.

A failed proof or check ends the build. Nothing unproven is ever synthesized.

## Paths the timing analysis does not hold to one clock (`settle.py`, `xrob.py`, `restore.py`)

(This step takes the constraints as they are. Whether they are true is `firstedge.py`'s question, below.)

The proofs above are about settled values: every register gets the same value on every clock once all logic has
settled. That is all a path needs when the timing analysis holds it to one clock. Three kinds of path are not held
to that, and there it matters how the logic is built, not only what it computes (a cell that computes the same
function can still glitch while one of its inputs changes):

- **Paths a constraint relaxes or cuts**: the ARM7's 2-clock paths (87 registers to 240 on the card), the fabric's
  request registers to the I/O registers (70 to 2,889), the multicycles between the 67 MHz clock and its doubled
  clock, the PSRAM, SDRAM and dcfifo ones, false paths, maximum and minimum delays. Each is valid because the
  capture register ignores the launch register while its path settles: an enable that is 0, a selector that points
  elsewhere.
- **Paths between clocks no constraint relates** (the asynchronous clock groups) **and from input pins.**
- **Asynchronous inputs** (clear, preset) **and pins driven through logic**: a glitch there acts at once.

The route rebuilds logic, so it could build a capture register's logic in a way that no longer ignores a launch
register that is still settling, with the same function and a clean timing report. The step that closes this:

1. The constraints view's Tcl (in `run.sh`) logs every `set_multicycle_path`, `set_false_path`, `set_max_delay`,
   `set_min_delay` and `set_clock_groups` as the timing analyzer executes it, with the objects it names, and every
   clock with its source (`netopt/sdc_exc_rtl.txt`). Nothing is read from the constraint file's text.
2. `settle.py` finds, for the launch registers of each 2-clock constraint within one clock, the registers whose
   value proves that none of them changed at the edge before: the ARM7's phase at 1, the fabric's `io_go2` at 1
   (12 such witnesses on the card, each proven with BDDs on the RTL synthesis's netlist, resting on 37 state
   machines it proves to be in one state at most). In those states nothing of that constraint is still settling, and
   the proofs above cover them. A state machine whose proof goes over the size limit in one piece is proven for every
   two of its states by themselves, which says the same, and the log names it. Before that a quick search (random states
   with one state active, one clock edge) rules out the groups of registers that are no such machine.
3. `xrob.py` decides, for each capture cell and each launch point, whether the timing analysis holds that path to
   one clock. It does not when the launch point is an input pin, when the two clocks are in different groups of a
   `set_clock_groups`, when a false path or a maximum or minimum delay names the pair, or when the most specific
   multicycle path naming the pair moves the hold check (`-setup 2 -hold 1`: the data may arrive anywhere in two
   clocks, so one capture edge falls inside that window; `-setup N` alone keeps the window at one clock).
4. Every capture pin with such a launch point behind it, and logic that differs from the RTL synthesis's, is
   evaluated in both netlists with three values (0, 1, unknown). Each such launch point is either settled or still
   changing (unknown), on its own, so every mix is a case; every other register, memory output and DSP output is a
   variable; a cell's output is known only where it is the same for every value of its unknown inputs. The netlist
   passes where, in every state without a witness, a register keeps or takes a known value wherever it does after
   the RTL synthesis (the register as a whole, `ena ? (sclr ? 0 : sload ? asdata : d) : q`: the proofs compare
   that, not each pin), and a memory's or DSP block's pin is known wherever it is after the RTL synthesis (but the
   data and address of a write port whose write enable is known 0). A cell that also reads another kind of relaxed
   launch point is checked in the states with a witness too. A register whose value after such an edge is never
   read passes: the check proves that every reader is known without it at the next edge (the ARM7's result
   register, loaded in the phase after which its flags' enables are 0).
5. An asynchronous input, or a pin behind logic, must have the RTL synthesis's logic cell for cell.
6. A pin that fails, or that the evaluation cannot decide within its size limit, gets the RTL synthesis's logic
   back (`restore.py`): the cone is copied cell for cell down to nets the netlist still has as built; a register is
   restored as a whole; a cell of a carry chain is restored in place. The result is proven against the netlist
   before, and `xrob.py` runs again (up to four times) and must pass.
   - The proof is `seqeq.py`'s or, where that sees no difference but leaves a pin undecided, `wholeeq.py`'s; `run.sh`
     does this for every step that `seqeq.py` proves. `seqeq.py` cuts both cones at nets with the same name that are
     proven the same function. A copied cone can run past such a net where the old one is cut at it, and then two
     equal functions look different over the cut: that stopped #4423 (twelve bits of `nds_sys`'s read register) and
     #4433 (`nds_sys`'s `rw_g[4]`). `wholeeq.py` cuts nothing: both netlists in one and-inverter graph over the
     outputs of registers, memories, DSP blocks and pins, and ABC on every pair that is not the same literal. It
     proves #4433's repair in 5 s and #4423's in 9 s. Of 17 planted changes it accepts four, which random simulation
     of both netlists confirms change nothing, and refuses 13, two of them unseen in 4,096 random patterns.
   - A bit of a carry chain that the netlist no longer has as built is copied as a chain: the RTL synthesis's cells from
     the chain's start to that bit, with their carries. Only a bit at most three cells from the start is written as plain
     logic, one or two tables. (Until NDSPlay082 every such bit was plain logic, one table behind the other.)
   - A repair of several cells that is not proven is made again in two halves, each with its own proof, down to one
     cell; one cell that is not proven with a gate gets its whole cone back. What is not proven then stops the build.
   - The first check (`look`) and the repair (`robust`) are two stored steps, and `restore.py` and `wholeeq.py` are only
     in the second one's key: a change to them repeats neither the passes nor the ten minutes of the first check.
   - A stop leaves `netopt-stop.tar.zst.log` among the fit job's archived logs: the logs, the lists and the netlists of
     the step that stopped, enough to repeat it without a build.

The check is relative: it takes the normal synthesis's netlist as the reference for what a settling path may reach.

Measured on the netlist the route gives before this step for 2d6a8a0eb (the NDSPlay063 card, `9asRZUQAY`, 28,208
logic cells): 1,313 pins fail, 836 of them memory and DSP pins, 180 of the others not decided within the size limit; 336
cells are copied from the RTL synthesis and 265 go, so the netlist grows by 71 cells (32.7 ALMs at the estimate's
weights), and the second run passes with nothing left undecided. The check that takes all relaxed launch points as
changing at once, without the witnesses, restored more (126 cells, 62.0 ALMs) and still let three pins through.
102 s for `settle.py`, then 966 s and 231 s for the two runs, with two processes on a loaded machine.

Mutants (`mutants.py`), each the same function as the proven netlist, so that every equivalence proof passes it:
`two-clock` (a register's enable behind a 2-clock constraint can glitch), `crossing` (a register's data, with a
register of another clock), `bus` (a glitch into a register that only captures from another clock, a synchronizer's
first stage), `memory` (several pins of one memory: all must be listed), `read` (a register that passes because
nothing reads it, once something does), `async` (one more cell in the logic of a clear), and on the source side
`witness` (a launch register that can load at one more edge) and `states` (a state machine that can be in two
states). All caught. The harness was itself tried on the two versions of `xrob.py` before this one
(`NETOPT_MUT_XROB=DIR`): the first lists 1 of the 4 rebuilt memory pins (`memory` not caught), the second takes all
relaxed launch points as changing at once and passes the glitch into the synchronizer (`bus` not caught).

`NETOPT_XROB=0` leaves the step out, to measure what it costs; never for a card.

**What this step did to NDSPlay082 (#4505, #4506: -22.8 ns, 706 endpoints).** `settle.py` gave up the fabric's state machine
at the size limit without a word (the DMA set made its logic larger), and 7 of the fabric's 8 witnesses went with it.
`xrob.py` then took the fabric's request as changing in every state: 856 pins failed instead of 18. `restore.py` put them all
back, and wrote the divider's 65-bit carry chain as 65 tables in a row: 52.6 ns by the estimate below. Every step was proven,
because the function was right. With the machine proven two states at a time, 56 pins fail, their repair needs no
chain, and the netlist is 431 cells smaller. Planted: four bugs in a copied chain (`wholeeq.py` refuses all), and the fabric's
state machine able to be in two states in two ways (not proven, and its witnesses gone, both times).

### No path much deeper than after the RTL synthesis (`deep.py`)

The last step before the netlist goes back to Quartus, half a minute. For every register and every input of a memory or DSP block it
compares `late.py`'s estimate of the longest path (cell and wire delays as placed fits have them) with the RTL synthesis's. The build stops
where the netlist's is more than 1.5 ns (`NETOPT_DEEP`) over both that end's own and the longest of its clock after the RTL
synthesis, or more than 3 ns over its own and over three fifths of that longest one. The steps before the repair move delay
between ends by at most about 2 ns (NDSPlay082), and the longest path of the whole netlist ends 0.6 to 0.8 ns shorter than the RTL
synthesis's. #4505's netlist: refused, three ends, the worst 33.5 ns over. Planted: 12 cells in front of a register that is late
already (refused), 5 cells (refused by the second rule), 1 cell (passes, as it should). It is an estimate, not the fit: a netlist
that passes can still miss timing.

### Two single multipliers in one DSP block (`macpair.py`)

The chip has 66 DSP blocks. A block holds two independent 18x18 multipliers, but the RTL synthesis writes one atom per multiplier, and
the fitter joins two of them only where that still works after it has packed registers into the blocks: in every fit so far just the
ARM9's pair (67 atoms in the netlist, 66 blocks placed). The faster geometry engine needs one block more. #4427 (NDSPlay068, 68 atoms) stopped in the
fitter with "Cannot place the following 1 DSP cells".

`macpair.py` joins such atoms in the netlist: the second atom's multiplier becomes the first one's second half, with the same nets on
it. It works only as long as there are more than 66 atoms (`NETOPT_DSP`; 0 leaves the step out), and only on two atoms of the same module
instance that share nothing: no clock, enable or clear, no chain, no pre-adder, no product bit above 36 in use. On 068 that is the ARM7's
pair and then the ARM9's: 68 -> 66. No logic cell, register or net changes. The ARM7's comes first because it is nowhere near a timing limit.
The ARM9's worst path (`mq_a` -> `r_mid`) goes through a third block, which this step leaves alone, and the pair's two products are
registered in the same clock under the same enable, so both may still move into the block's one output register.

`macpairchk.py` shares no code with it. It takes every two-multiplier atom apart into products (operand nets, signs, sources, clocks,
settings, result nets) and compares the two lists; all other cells must be identical. `--bugs` plants 16 bugs (operand bits exchanged,
a sign, a width, the results shifted or exchanged, a product lost and others): all caught on 068's netlist. The read-back check
(`rtcheck.py`) then compares what Quartus holds with the joined netlist, as always.

### Paths given two clocks inside one clock domain (`twoclock.py`)

Some paths have two clocks although both ends run on the same one: the capture register takes nothing at the edge after
the launch register changed. The timing analysis cannot know that; a `set_multicycle_path` in `build_ds.sh` tells it, and
`twoclock.py` proves the claim on the synthesis's netlist in every netlist build, before the first step. For each entry of its list it
shows by induction from power-up on what the control registers can never do (two states at once, the divider running outside
the state that waits for it), and from that: at an edge where a launch register may change, no capture register
takes its data at the next edge, whatever everything else does. Then it compares the registers the constraint names with the
proven ones. `xrob.py` does the rest: no register may be less defined in the final netlist while the launch registers change.

- **The coverage divider of `gpu3d_front`** (2026-12-22): `u_epdiv` reads its operands from the span stage's registers
  in every step. The first step comes three clocks after the last of them loads, but the analysis gave the way `ep_sx` ->
  multiplier -> adder -> bit select -> two subtractions -> `n_lo[0]` one clock: the shortest end of all fits, and the
  one that failed #4338 (-0.395 ns at slow 0C). 31 registers launch, 20 take, 47 facts about 12 control registers. No logic changes.

### Is every two-clock constraint true? (`firstedge.py`)

A `set_multicycle_path -setup 2` with its hold line says: what these registers send may take two clocks. The registers behind it are clocked at
the edge in between all the same, so there they must hold, or take something that does not depend on what is still changing. The
timing analysis believes the constraint and never reports a path it gets wrong. A simulation has no delays and shows nothing. `xrob.py` above
compares the finished netlist with the RTL synthesis, which has the same fault. So a wrong one goes into a card unseen.

`firstedge.py` asks this for every such constraint within one clock, on the RTL synthesis's netlist, before the passes (four minutes; its result
is stored, and other constraints ask again without throwing the passes' results away). The register behind the constraint is evaluated with three
values: each launch register the constraint names may be changing, by itself, or not, and every other register has any value; states in which
`settle.py` proves that the launch registers stood still at the edge before are left out. The register must keep its value or take a known one.
A block's pin must be known (a write port's address and data only while its enable may be on). The build stops at the first constraint that is not true
and names the registers, with one state for each.

- **`FACTS`** in the tool lists the states `settle.py` cannot settle and a reading of the RTL does, each with its reason. They are taken as given:
  in all of them the fabric (or the front's divider) waits for an answer and holds its request.
- **`ONE`** names the state machines of which at most one state can be on. The step proves it by induction and then leaves out the states with two on.
- **`IDLE`** names registers that load in every clock, asked or not, such as the VRAM's address resolver. They may take a half-settled value when nothing
  reads them. The step proves that: with no reading state on, everything else is known although these are not, and a reading state
  only comes on at an edge at which they are known.
- **A register's own output** that comes back to its own input through a few cells (12 at most) counts as known: that way is short.
- **Limits.** Most registers are settled together in one evaluation; the others are looked at one by one, 15 minutes at most
  (`NETOPT_FIRST_SECONDS`). What is not decided or not looked at stops the build like a wrong constraint. Each worker's memory has an end
  (`xrob.py` `small`, `NETOPT_WORKER_MB`, 3 GB): the first version of a planted bug here grew to 18 GB and brought down a fit on the same machine.
- **What it found** (2026-12-24). In NDSPlay082 (#4505, #4506) the fabric's request had two clocks into `nds_vram`, but with `DMA_VRP`
  that unit takes it in the request's first clock: 84 registers, by estimate 10 to 13 ns of the 14.9. And in every card up to NDSPlay084
  the word of a burst write to main RAM (`nds_psram` `swq`) had two periods of the 100 MHz clock to the chips' data registers, which load
  every clock: the constraint named the small memory in front of it with a wildcard, and Quartus had folded the register into that memory. Measured
  on NDSPlay080's finished build: 7.3 of 9.9 ns, so no card was wrong. Both are corrected in `scripts/build_ds.sh`, and with that all
  1,462 registers and block pins behind such constraints pass. In the builds without `DMA_VRP` (netlists of NDSPlay083 and 084) the request's two
  clocks into the VRAM unit are true: only the 32 data registers of the burst word fail there, of 1,565 and 1,576.
- **Planted** (`mutants.py`): a register behind a constraint that loads at every edge; a register that copies a launch register at every
  edge, named in the constraint as well; the settled states not left out for a register that needs them. Planted by hand for `IDLE`, on the netlists
  of 083 and 084, and caught: an I/O answer a clock early (64 of 110 proofs fail), the VRAM asked without the fabric waiting (19 of 337),
  a register that takes the resolver's result at every edge (1 of 337).
- **Not covered:** constraints between two related clocks (main RAM's write data and address, the 134 MHz logic). They need their own look at the RTL
  and the path's length on a finished build.

## Optional: registers that are never set (seed letter `Y`, with `Z`)

`seqconst.py` finds the registers that are 0 from power-up on whatever the inputs do: every register starts as a
candidate and leaves when its next value can be 1 while all remaining candidates are 0 (random simulation first,
then an exact BDD sweep; the result is the sweep's fixed point). Registers the source asks to keep and registers
that drive a pin are never candidates. `tiezero.py` removes them and ties their readers to the value they then
see, and the passes above simplify what that leaves. `seqcheck.py` proves it independently: the new netlist is the
old one but for those registers and tied inputs; each removed register powers up low and has no preset; and by
induction, with all of them at 0, each one's next value is the constant 0 for every value of every other
register, memory and pin. Mutants: a register that is not constant added to the list, and a reader tied to the
wrong value, both caught.

This step is equivalent **from power-up on**, not in every state: it relies on the device's power-up level, as
Quartus's own "stuck at" removals do. On the card it removes 58 registers: 36 high bits of the 3D raster's x
fields that no coordinate reaches, the control registers of a divider that only anti-aliasing starts, and single
bits in eight other places.

## Optional: registers that are never 1 together (seed letter `B`, with `Z`)

The two-register form of `Y`. `pairs.py` starts from every pair of registers of one clock that some logic cell
reads within two levels (both power up low, neither has a preset or an asynchronous load): 163,084 pairs on the full
card. A pair leaves the set when both next values can be 1 in a state in which every pair still in the set holds:
first by random states that satisfy every pair (300 rounds leave 71,900), then exactly, by a BDD of "both next
values are 1" over the register outputs and free nets below, with the pairs among those registers of the same
clock as the hypothesis; registers of other clocks stay free, and a BDD over 30,000 nodes counts as "can be 1".
When a sweep removes nothing, the set is an inductive invariant: it holds at power-up (all 0), an asynchronous
clear keeps it, and every clock edge keeps it. On the card: **1,443 pairs** (state machines, select lines, flags).
`pairscheck.py` proves the list independently, base and step for every pair, with a limit of 2,000,000 nodes and
no pair left unproven.

The simplification passes then treat the states with such a pair at 1 together as states that cannot occur (one
conjunction in the pass's observability condition, `mfs.py`), and `replay.py` proves every step under the same
list: where the old and the new function of a cell differ and no listed pair is 1 together, no sink can tell.
Every later netlist of the run has the same registers with the same values from power-up on, so the list proven
for the passes' input holds for all of them. Like `Y`, this is equivalent **from power-up on**, not in every
state. Mutants (`mutants.py`): a pair with a counterexample added to the list and every second pair taken off it
(both: the list no longer proves itself, `pairscheck.py` FAIL), and the steps of pass 1 proven without the list
(`replay.py` FAIL: some steps hold only because of it).

Measured on the full card: offline, one further standard pass on the restructured card takes 25 estimated ALMs with the list and 9 without it
(16 from the pairs, 217 more cell inputs gone); the miner takes 15 to 25 minutes with four workers. Gate: see the
results doc.

## Optional: data logic on the registers' own control inputs (seed letter `C`, with `Z`)

A register has inputs that cost no logic cell: a synchronous clear, a synchronous load with its own data pin, and a clock
enable. A LAB has one clear, one load and three enables for all its registers, so a control pays when a group of
registers can share it. The RTL synthesis uses them where the source is written that way; `ctl.py` looks at the finished
netlist. For every register's data cell it takes the states of one or two of its inputs in which the cell's output is 0, is one
other net or a constant, or is the register's own value; where one net (or one existing cell, or one new cell) says "one of
those states" for a group of at least 8 registers (`NETOPT_CTL_MIN`), the group takes it as clear, load or enable, joined
with the control it already has, and the data cell drops the inputs it no longer needs.

**No register on a late path changes** (`late.py`, since 2026-12-22). A load or clear pin needs its net 1.07 ns before the
clock edge, the data pin 0.31 ns. The first version compared logic levels only and gave the ARM9's store data `m_wd` a load
from the last net of its longest path: #4317 and #4318 failed by 0.58 and 0.54 ns, 45 of their 56 failing endpoints at
that load. `late.py` estimates when each net is ready and when each register needs it, from the pin and wire delays in the
reports of placed fits. A register behind 0.6 (`NETOPT_LATE`) of its clock's longest paths or more, or fed from another
clock, keeps its cells and its controls, and no net that is ready so late becomes a control. Checked against the endpoint
slacks of five placed fits (#4265, #4266, #4268, #4317, #4318; `latecheck.py`): of the 138 registers with less than 0.6 ns
in one of them all are kept, of the 589 below 1.0 ns 576, of the 1,277 below 1.5 ns 1,228.

Last, groups of registers with one load exchange their data and their load data, the load inverted, where the data is a wire
and the load data comes from a logic cell. A register with a load gets its data through a logic cell in any case (the load
data takes the ALM's direct input), so data that is a wire costs half an ALM and data from a cell costs nothing. Whole
groups only: no new control set. `NETOPT_CTL_TURN=0` leaves it out. And a register with a load whose own data cell can
take the load and the load data as well, in four inputs or fewer (`NETOPT_CTL_UNLOAD`), gives the load up.

`seqeq.py` proves it: a register's next value is now compared as a whole function of its data, enable, clear and load
nets, so a register may differ in which of these it uses. `xrob.py` knows a register whose controls differ in the same way,
and `restore.py` gives back the RTL synthesis's controls where a relaxed path needs them.

**What it is worth, from fits.** The first version moved 1,926 registers; the synthesis's estimate said 383 ALMs. The same
source placed without it needed 18,334 and 18,258 ALMs (#4305 and #4306, 1,857 and 1,851 LABs: no fit), with it 18,102
twice (#4317 and #4318, 1,848 and 1,845 LABs): 156 to 232 ALMs. The control sets are not what it lost (LAB-wide conflicts
31 ALMs against 13 to 15); a register that gets a load costs about 0.15 ALMs, and more than two thirds of the 1,243 new
loads only took inputs off a cell that stayed. `ctl.py` now uses prices from these fits and makes a move only for 0.1 ALMs
or more. On the same netlist: 481 registers (clear 234, load 211, enable 36) by 51 nets, 5 of them new cells; with the
restructuring step twice after it 27,961 cells for 28,303, about **110 ALMs** (90 to 150 by three sets of prices). No
late register's estimate gets longer by more than 0.2 ns, and 1,279 of the ARM9 core's 1,282 registers have the same cells
as before, all the way down.

The synthesis option for the same idea (`FORCE_SYNCH_CLEAR`, fit #4189) added more than twice as many small groups and
needed 10 LABs more than without it.

## Optional: cones split again (seed letter `D`, with `Z`)

The synthesis fixes where one cell ends and the next begins, and nothing after it moves that border: the passes drop inputs
and merge cells, but a cell of six inputs below a cell of four stays one, though the same function is often two cells of
five. `resplit.py` takes a cell and up to two more that only it (or they) read as one function of up to twelve nets, works
out its table and looks for the cheapest cells that build it again: every group of two to five inputs that can go through
one new net (with one input shared by both sides, too), and every existing cell that can stand for some of the inputs.
Three rounds, each on the result of the one before.

- **Values that never occur.** Up to three levels of logic before the cone's inputs, as far as they read at most 14 nets, are run
  through every value of those nets; the table counts only for what the cone's inputs then are (two of them may be decoded
  from the same bits). Those nets are free, so nothing is assumed. `resplit.py` writes, for each cone it changed, the nets over which
  old and new are the same, and `seqeq.py` proves the cone over them (a hint, not an assumption: 1,395 of 1,395 in 5 s).
- **Paths the timing analysis does not hold to one clock.** Without care, a new split can make a register see an unknown value where it
  did not before (140 pins on the card). So for each cone with an input that can be unknown in the path check (4,377 nets),
  the new cells are evaluated beside the old ones with every mix of 0, 1 and unknown on those inputs: the output must be known, with
  the same value, wherever it was. A cell never gets less known when an input gets more known, so no pin can get worse.
- **The prices** are those of a full chip. #4265 (18,220 ALMs) used 33,912 of the 35,282 halves of its logic ALMs, a cell of six or
  seven inputs counted as two, and lost 393 more ALMs to the LABs' input limit: so a wide cell costs 0.85 to 1, a smaller one half an
  ALM, and every input 0.02. A cell of five inputs is a little dearer than one of four, because the other half of its ALM can only
  take a cell of three inputs or fewer, or one that shares inputs.
- **Timing: no late path gets longer** (since 2026-12-22). `late.py`'s estimate is carried on from each new root through all that
  reads it. The change is given up where a register's input would be ready later than before and behind the limit of its clock
  (0.6 of its longest paths, the rule of letter `C`), or an input a path from another clock ends at, or one of a RAM, a DSP block
  or a pin. The rule of levels stays beside it: a root is ready no later, or later only where every path through it stays four
  levels shorter than the deepest path of the clock that takes it.

The restructuring step runs once more after it. Settings: `NETOPT_SPLIT_CELLS` (3), `_INPUTS` (12), `_CARE` (3 levels, 0 without), `_LEAVES`
(14), `_GAIN` (0.03), `_SLACK` (4), `_WIRE` (0.02), `_PRICE`; `NETOPT_LATE` (0.6).

Result on the 0.6.0 release's netlist, after the register controls that leave late registers alone (2026-12-22; prices, not a fit): 1,386
cones split again in three rounds, 27,961 -> 27,717 logic cells, and the restructuring after it leaves 27,638. By the three
prices -301 / -175 / -359 ALMs. All cones the hint files name were proven over the nets named there. Of the 7,956 late
registers none is later by 0.2 ns or more; the changes add up to 13 ns later and 609 ns earlier. 886 changes, 235 ALMs by the
prices, were given up because a late path would have got longer: the first version, which went by levels alone, took them, saved
about 200 ALMs more and made 2,104 late registers later. It never went into a fit.

## Optional: the fog density's clear from registers (seed letter `f`, with `Z`)

`gpu3d_fpass` takes a pixel's fog density as `T0 + floor((T1 - T0) * f / 2^17)` (T0 and T1 in 0..127, the fraction f below
2^17; off the table it is T0) and makes 127 or more 128. The synthesis takes that comparison from the sum, so one net behind
a multiplier with no register, an adder and three cells cleared `fog_dt[6:0]` in one clock: the path that failed in #4332
(-0.445 ns at slow 0C) and #4335 (-0.304). No step that proves logic can shorten it, because none knows what a multiplier does.
`fogsat.py` does: the sum lies between T0 and T1, and only f = 0 gives T0 itself where T1 is smaller, so the density
is 127 or more exactly when **T0 = 127 and (off the table or T1 = 127 or f = 0)**. That is three cells from the registers in
front of the multiplier; one logic cell more in all.

- **The proof** (`fogsat.py prove`, about 40 s): the cells behind the clear, in the netlist before and in the one after, are evaluated
  for every T0, T1, f and table bit (2^32 cases, one bit of a long integer each), with the multiplier as the product its
  parameters and pins say it is; both must equal the source's formula in every case. What the clear depends on must be registers,
  the same 32 in both. Then the net is cut in both netlists and `seqeq.py` proves all the rest the same.
- **It only knows this one place**, found by its registers `fog_dt`: if the multiplier's parameters or pins, the loads or the
  clears are not just as described in its head, it stops the build. Planted bugs (`mutants.py`): the clear without the f = 0
  term, without the T1 term, with one bit of f too few, and a cell elsewhere in the fog block inverted.
- By the timing estimate the clear is ready 8.1 ns earlier, and the density's own data, behind the multiplier and the adder, has 4 ns to spare.
- The source can say it itself (one line for `LOW` and `PA`); then this step has nothing to do and is taken out.
## Optional: windows mapped again (seed letter `K`, with `Z`)

Quartus maps the whole design once, and the steps above change one cell, or two or three, at a time. `remap.py` takes a window of 12
to 60 neighboring cells, lets ABC build its function anew from the and-inverter graph up with 16 recipes, and puts the best form in.
Several rounds, each with other windows; in some of them (`s`) `resplit.py`'s search runs over the whole netlist instead, by the prices and the rule
for time of this step.

- **The recipes** (`RECIPES`) are one to three passes: a structure (the cells' own, common cubes first, rewritten by `&syn2` to `&syn4` or
  `resub`), with or without choices of structure (`dch`), mapped by `if` for area by a price list or for time, then `mfs2`. 320 such recipes
  were tried on 320 windows of the card; these 16 are the best together and get 85% of what all 320 get. ABC starts once per window, so
  a recipe more costs little.
- **What a cell costs.** An ALM takes one cell of six or seven inputs or two smaller ones. In a placement of NDSPlay079 (every cell's place read out)
  95% of the 3,170 cells of six inputs have their ALM to themselves; of the cells of five inputs 19% have no partner, of those of two to four
  inputs 8 to 9%. `HALVES` says so and adds 0.02 an input (`resplit.py`'s prices); `ESTIMATE` is Quartus's own list before
  the placement, which calls a wide cell cheaper. A form is taken only if neither calls it dearer. Over the 32 fits of the
  route (11 netlists) the fitter's "ALMs needed" moves by 0.76 (+-0.08) of what the whole and half ALMs say.
- **Time.** Each input of a window has its time by `sooner.py`'s estimate and each output the time it may take by `hot.txt`, both given to ABC. After that every end
  behind the window is worked out again, and a form is taken only if it adds less than 0.2 of `sooner.py`'s risk for each ALM it saves. In all the risk falls.
  Clocks `hot.txt` does not know (the bridge's 74 MHz, audio, video) count each for itself: no path may get longer than that clock's longest
  is now and 1 ns.
- **Depth.** `deep.py` refuses a netlist with an end 3 ns later than after the RTL synthesis (and over three fifths of its clock's longest). So no net may
  get later than that leaves, less 0.7 ns for what the steps after this one add. Without this rule the netlist of NDSPlay082 was refused at the end: an address
  bit of the ARM9's register file was 3.2 ns later, though 4 ns from late by `hot.txt`.
- **What stays as it is:** cells with one input or seven (the rounds `s` take them), arithmetic cells, logic behind an asynchronous input or a pin.
- **Paths the timing analysis does not hold to one clock.** ABC knows two values, `xrob.py` three. So where an input of a window can be unknown there, ABC
  must also prove, for every mix of 0, 1 and unknown on such inputs, that each output of the new form is known, with the same value, wherever the
  old one's was. A cell never gets less known when one of its inputs gets more known, so no pin of the path check can get worse. `test_remap.py` holds
  that proof against a full count on small random networks, with forms that keep what is known and forms that lose it.
- **Proof.** Every form ABC gives is read back and compared with the window it is for (`cec`) before it can go in; one that differs is dropped and counted.
  In one of the first runs without that check one window came out wrong and `wholeeq.py` refused the netlist. The cells of a window are built differently
  inside, so `seqeq.py`'s cuts do not fall together: `wholeeq.py` proves the netlist over whole cones, every input of every register, memory, DSP
  block and pin (two to four minutes). Not decided: the step is left out and the log says so. A difference stops the build. Planted bugs
  (`mutants.py`): an output inverted, one mask bit between registers, a new cell inverted, a new cell that reads another net.

The rounds: 40, 20, s, 60, 30, 15, s, 12, s. On NDSPlay082's netlist the first seven gave 420 ALMs by the prices in 19 minutes (10 processes on a busy
machine). Nine more (45, 12, s, 25, 60, s, 35, 18, s) gave 73 in 24 minutes, a third of that from 12, s.

Settings: `NETOPT_REMAP_ROUNDS` (the rounds' window sizes, `s` a splitting round), `NETOPT_REMAP_ALTS` (4 forms tried per window, and two more in time), `NETOPT_REMAP_RISK` (0.2),
`NETOPT_REMAP_FREE` (3 ns for an end no fit was short of time on), `NETOPT_REMAP_DEEP` (0.7), `NETOPT_REMAP_ROOM` (2.7 ns: what an output's required time leaves).

## Optional: the late net round the logic (seed letter `S`, with `Z`)

Everything above saves room; this step spends some. `sooner.py` takes a net `o` near the end of a long path and a late net `s`
up to a few cells before it, builds the cells between them twice from what is ready early, once for s = 0 and once for
s = 1, and lets `s` choose at the end: `o = s ? o1 : o0`. Most of the doubled cells lose inputs, become wires or exist already.
It also gives a net two readers share its own copy for the late one, and moves a reader to such a copy.

- **Which nets.** `hot.txt` (`hotlist.py`) lists the registers and the inputs of RAM and DSP blocks that were short of time in placed
  fits of this netlist, each with its limit: how late `late.py`'s estimate may find it before a fit has none to spare. The
  limit less the estimate is an end's room.
- **What a change is worth.** Nine placed fits, each foretold by the others: of the ends the estimate gave 0.5 to 1 ns of room 3.4 in
  1,000 failed, with 1 to 1.5 ns 1.0, with 1.5 to 2 ns 0.2 (ends that failed for one reason counted once). So an end's risk is about
  1.3 in 1,000 at 1 ns and falls by e for every 0.65 ns more, and a change is worth what it takes off the sum over all ends behind it.
- **The cold corner.** HOT comes from the endpoint reports, which are of the slow corner at 85C. At 0C wires are a little faster and
  cells slower: of the ends that failed in nine fits most had 0.1 to 0.3 ns more at 0C, those behind a multiplier without registers
  0.3 to 0.47 less. So every such multiplier on a path counts 0.4 ns more.
- **Proof.** Each new cell is the old one with `s` at a constant, so what the path check knows does not get worse: where `s` is
  unknown the old chain knew `o` only if both sides are the same. `seqeq.py` proves the result, and the path check runs after it.

Settings: `NETOPT_SOON_ALMS` (60, by the prices of `resplit.py`), `NETOPT_SOON_WORTH` (0.2: what a change must take off the risk for each
ALM), `_ROUNDS` (12), `_CELLS` (14 between s and o), `_RISK` (0.65), `_SPREAD` (0.3).

On the 0.6.0 netlist (that of #4337) the sum of the risks, 1 for an end with 1 ns of room, falls with the ALMs spent as follows; 2,103 is
2.8 failed ends a fit by the rate above.

| ALMs | 0 | 20 | 40 | 60 | 80 | 100 | 160 | 250 |
|---|---|---|---|---|---|---|---|---|
| risk | 2,103 | 1,286 | 1,108 | 1,019 | 964 | 881 | 809 | 732 |

With 250: 482 nets ready sooner, 416 new cells; 27 inputs left with less than 1 ns of room for 164, 254 for 1,279 with less than 1.5.

`hot.txt` belongs to one netlist: after a change of the RTL most names stay, but the list should be made again from the next
fits (their `timing_endpoints.log` and the netlist each placed). A name that is gone does nothing.

**The list since 2026-12-23** is for the fast geometry engine (cards 068 on). It comes from the endpoint reports of #4429, #4434, #4435 and
#4437, each with its placed netlist, and card 075's netlist before this step as `NET.pkl`. Making it again takes 20 seconds. On that netlist, 60 ALMs each:

| | risk | inputs with less than 1 ns | 1.5 ns |
|---|---|---|---|
| before the step | 2,296 | 486 | 1,363 |
| after it, with 0.6.0's list | 1,273 | 239 | 593 |
| after it, with this list | 500 | 49 | 189 |

**Since 2026-12-24** (NDSPlay086) that list has lower limits for the 28 buses and ports that were late in one of the nine fits #4500, #4503, #4504, #4507,
#4509 to #4512 and #4514 (NDSPlay080 to 085): the ARM9's operand and fetch registers, the line buffer's data and the edge step in the raster, 153 lines. `hotmix.py` puts them in.
A whole new list from those fits is no good, since each of them was placed after this step: an end it had made shorter gets longer wires, its slack stays,
and its limit would drop with every new list (118 buses below 0, most of them in the 2D unit, which was on time in all nine). On NDSPlay082's netlist, 60 ALMs each (the list still without #4514):

| | risk | ends with less than 0 ns | 0.5 ns | 1 ns |
|---|---|---|---|---|
| before the step | 1,173 | 12 | 107 | 185 |
| after it, with the list of 12-23 | 481 | 6 | 13 | 72 |
| after it, with this list | 408 | 0 | 1 | 45 |

(all three by the new list's limits). 0.6.0's list has only 25 of the engine's 92 buses that are short of time now; the lighting unit's registers, where #4437 failed, are not in it.

**Since NDSPlay086's fits** (2026-12-24 evening) the list is from ten fits of four netlists, #4504, #4509 to #4512 and #4514 to #4518, for 086's netlist before letter `K`:

    hotlist.py FIT.log=PLACED.pkl ... BEFORE_K.pkl > new.txt;  hotmix.py hot.txt new.txt - LOGS OF 086 > hot.txt

- **Ends no fit listed.** The list before said nothing about most ends that turned out short: of the 118 buses with less than 1 ns in 086's four fits it named 63. Letter `K` gives an
  end without a name 3 ns to get later, whatever it has. Now a line `free ESTIMATE NAME` says how late, by the estimate, the latest such end of a bus was when it was placed, and `K` and `S` measure
  its 3 ns from there (`sooner.py`, `Limits.of`).
- **Memory data.** A block's data port counted with the time of whichever bit came last in the netlist; now with its latest.
- **Which limits.** `hotmix.py` takes the new list's lines where the old one has none, where they are higher, and for the buses late in the newest fits.

Would a list made before have named what was short of time after? `hotrecall.py PLACED.pkl LOGS LIST...` puts all 3,986 buses and ports in order by the room a list foretells and counts how many of those short of
time in fits it has not seen are at the top. Lists from the six fits of 081, 082 and 085, asked about 086's four:

| buses with less than ... in 086's fits | | 0 ns (9) | 0.3 ns (26) | 0.6 ns (58) | 1 ns (118) |
|---|---|---|---|---|---|
| the estimate of the delays alone | first 200 / 800 | 4 / 9 | 5 / 23 | 18 / 51 | 46 / 101 |
| the list 086 was made with | first 200 / 800 | 6 / 6 | 19 / 19 | 37 / 40 | 55 / 63 |
| a wholly new list | first 200 / 800 | 8 / 9 | 24 / 26 | 49 / 56 | 89 / 112 |
| the two mixed as above | first 200 / 800 | 8 / 9 | 20 / 26 | 38 / 54 | 76 / 106 |

So the reason given above against a wholly new list does not hold for naming the ends: it named them best. For the two steps the mixed list is the better one all the same. `K` and `S` on 086's
netlist with each list, and the risk that was left by the limits of each (60 ALMs for `S`; ALMs by the price lists halves / Quartus / whole):

| made with | ALMs `K` saves | risk by 086's list | by the mixed list | by the wholly new list |
|---|---|---|---|---|
| the list of 086 | 444 / 404 / 560 | 421 | 1,688 | 2,956 |
| **the mixed list** | 415 / 374 / 516 | 427 | 1,004 | 2,157 |
| the wholly new list | 409 / 375 / 512 | 444 | 1,120 | 2,122 |

The mixed list is within 2 % of the best by all three. The ends that were late in 086's fits have, with it, this much room more than in 086: the ARM9's write register `eu.wa` 2.4 ns, the 2D unit's
`vpend` 1.8, the fabric's `pw_a` 1.4, VRAM's `st.S_CPU` 0.9. The ARM9's write data `m_wd` has none (0.8 ns of room, as before). It costs 29 ALMs of `K`'s saving.
Twice the ALMs for `S` (120) would take the risk from 1,004 to 864 and leave `m_wd` and the flags `cpsr_s` where they are: both hang on the top of the adder's carry chain (`m_wd` for a
saturating add only), which this step cannot go round. So 60 stay.

**Only fits of netlists close to this one.** A fit counts for a register if its last cell and its controls are the same, but the logic before that may be another. With six
fits of the 067 cards added, the limit of `nds_video` `w_scr` came out 1.6 ns lower than from these four.

## The short route: a small change on a finished netlist (seed letter `b`, with `Z` and `Y`)

The steps take over an hour on a change of one constant, since every key hangs on the whole netlist. With the letter `b` the build takes the
finished netlist of an earlier build instead, the base, and gives it the new RTL's logic where an input's function differs (`graft.py`). The seed
string keeps the base's letters and gets the `b` at its end; those of the steps left out do nothing then.

- **The base.** `base.txt` names it: the commit, the seed letters and the SHA-256 sums of two netlists, `z0.vqm` (its RTL synthesis without the
  registers that are always 0) and `xr.vqm` (the finished netlist before the DSP pairing). Both lie in `~/.cache/nds-netopt-base/<commit>-<letters>` on
  the Desktop and the Laptop. A new base is a run's `z0.vqm` and `xr.vqm` (from the store, or with `NETOPT_KEEP=1`) and a new line in `base.txt`.
  Not one made with the letter `B` or `f`: what those two steps prove holds for the old RTL's states and multiplier only.
- **What is compared.** The new RTL's synthesis with the base's, both without the registers that are always 0 in their own RTL: every register's
  next state and every input of a memory, DSP block or pin, as functions over registers, memories, blocks and pins by name. Where the function is
  the same, the base's logic stays. Where it differs, the new logic is copied cell for cell (`restore.py`) down to nets the base has just so. A register
  only the new RTL has is added; one it no longer has goes; one the base had dropped because nothing read it comes back when the new logic reads it.
- **Registers under another name.** Of registers that always hold the same value `quartus_map` keeps one, and any change of the RTL can make it keep
  another one. For NDSPlay087's two lines in `nds_save_read` it did so with three pairs of the ARM9 (`eu.lbw[0]` became `eu.msr_mask[0]`, `eu.mul_yh`
  became `eu.cp_op[1]`, `ctrl[6]` became `ctrl[5]`). Compared by name that made 313 changed inputs, most of them on the ARM9's latest paths, where the
  raw logic would have come back. `graft.py` now looks for such pairs first (same clock, clear, power-up value and next state) and gives the base the
  new names. That left 19 changed inputs, all in `nds_save_read`. `graftchk.py` does the renaming itself, from `graft.names`.
- **When it stops**, with the message to build without the `b`: more than 300 inputs differ (`NETOPT_GRAFT_MAX`); a memory, DSP block, pin or
  clock differs, or a register's clock, clear or power-up value; a changed input at `clk_sys`, `clk_mem`, `clk_2x` or the early `clk_sys` lies deeper than
  `deep.py` allows, or gets later than in the base and has less than 1 ns to spare by `hot.txt` (`NETOPT_GRAFT_ROOM`).
- **What it says.** `netopt/summary.txt` starts the step with "SHORT ROUTE, not a full run" and the base's commit, then lists the changed inputs by
  clock and bus with the estimate of their time and their room; `netopt/graft.txt` has every one. The fit's `result.txt` and the receipt of
  `prequeue.py` (run it with the `b` in its `--seed`) say the same.
- **Proof** (`graftchk.py`, knows nothing of `graft.py`). All four netlists go into one and-inverter graph. Every register, memory, block and pin of
  the result must be the new RTL's, and every one of its inputs must either have the new RTL's function (*direct*), or be one the change does not
  touch: the new RTL has the base RTL's function there and the result the base's (*kept*). The second way leans on the proofs of the base's own
  build. It is not taken for a function of a register the base no longer has.
- **Everything behind the step runs as always**: the path check against the new RTL's synthesis (`settle.py`, `xrob.py`, `restore.py`), the DSP
  blocks, the depth, the second synthesis, the read-back, the pins and the constraints. Before it, `firstedge.py` runs on the new RTL.
- **The base proven in one piece.** For NDSPlay086 `wholeeq.py` also compared the RTL synthesis (without its always-0 registers) with the finished
  netlist directly, past all steps: 140,482 inputs and next states the same, 139,430 of them the same literal and 1,052 by ABC, none undecided, 692 s on the
  Laptop. Only `sound|en_sk`, a register nothing reads, is gone. The log is with the base.
- **Test** (`test_graft.py DIR hot.txt`, with a run's `rtl0.pkl`, `z0.pkl`, `zero.pkl`, `xr.pkl` and `xr.vqm` in DIR; 20 minutes): changes made in the RTL
  synthesis's netlist. These must be proven: a counter bit read elsewhere (15 inputs), a carry chain with another input (20), three much-read registers under other names, a late input turned
  round, a register that was always 0 and is not any more (29), and from there back to the base. These must be refused: more inputs than allowed, a late
  input that gets later, a DSP block's input the new RTL leaves open (by `graft.py`, and by `graftchk.py` when it is there anyway). Planted bugs the check must catch: a changed input left out, one wrong bit in a copied cell (three times, each a bit that random
  values show), the register still taken as 0, an inverted cell elsewhere, two of the renamed registers
  exchanged. Each proven case is also simulated with 4,096 random values of all registers, without
  the graph and without ABC. A case takes 45 s to make and 25 s to prove. The test found one fault of the tool, which `graftchk.py` had refused: a
  copied cell of the top level got a name `vqm.py` cannot read. The first run on a real synthesis found another one: `quartus_map` numbers the outputs
  nothing reads anew in every run, and graft.py took seven DSP blocks for changed. The first case has such new numbers now.

**What came back of a change in placed fits.** `placedprice.py OLD.pkl FIT.rpt,... NEW.pkl FIT.rpt,... [STEP_IN.pkl STEP_OUT.pkl]` compares two placed netlists entity by entity, since one netlist's
total differs by up to 440 ALMs between two seeds. For letter `K` on NDSPlay086 (three fits against three of 085) 0.80, 0.99 and 0.86 of its price by the three lists, 357 to 482 ALMs
(`docs/results/room-remap-20261224` on main has it against 081 and 082 too).

## Variants (seed letters `W`, `U`, `V`, `T`, `Q`, `A`, with `Z`)

The restructuring step decides by a price per cell, and the three ways to price a cell disagree about parts of it
(`docs/results/room-review-20261219/README.md`, "What an ALM costs"): the synthesis estimate's own weights, what an
ALM can hold, and what the placed card fits show per entity. An estimate cannot settle that; the fitter can, and
cheaply while a build is too large: it stops after about nine minutes with the LABs it requires. Each letter is
the same proven flow with one switch, so that two such runs of one commit and seed measure the switch:

| letter | switch | what changes on the full card (063m) | estimate |
|---|---|---|---|
| `W` | `NETOPT_RESTRUCT=0`: no restructuring step | 104 cells stay unabsorbed, 190 stay wide | about +92 |
| `U` | `NETOPT_PRICE=est`: the step decides by the estimate's weights (seven inputs 1.0, six 0.776, fewer 0.455) | 386 cells absorbed (104), 188 narrowed by 75 new cells (149 by 56); 247 more six-input cells, 433 fewer of three inputs or less | about -51 |
| `V` | `NETOPT_REUSE_SMALL=1`: cells of four and five inputs read an existing cell in place of two to four inputs too | 245 cells narrowed by an existing cell (41); 279 fewer cell inputs, no cell more | about -1 |
| `T` | `NETOPT_RESUB5=1`: the simplification pass replaces two inputs of a five-input cell by one existing net of its window, as it does for six-input cells | 67 such steps; 63 fewer five-input cells, 120 fewer cell inputs | -11 |
| `Q` | `NETOPT_NARROW_MORE=1` with `V` and `T`: a cell of three inputs or more reads an existing cell wherever that cell and fewer of the cell's own inputs determine it (`restruct.py` `reuse_more`); the simplification pass's step on cells of three and four inputs too | 478 cells narrowed by an existing cell (271 with `V`), 295 fewer cell inputs | -24 against `VU` |
| `A` | `NETOPT_ROUNDS=2` and a larger simplification window (`NETOPT_WINDOW=4,3,120,24,80,200000`, `NETOPT_NDIV=128`): after the restructuring step one more pass and the restructuring step again | offline: the further round 63 cells absorbed, 9 narrowed by 3 new cells, 264 by an existing cell, 125 simplification steps; the larger window 29 fewer cells and 257 fewer cell inputs in pass 1 | about -56 and -19 offline; 35 minutes more per build |

Every variant is proven like the default: the restructuring step by `seqeq.py` against the passes' result (each
round against the step before it), the simplification steps one by one by `replay.py`.

What the fitter said (063m, the device has 1,848 LABs): `Z` 1,866 LABs required (#4250), `ZW` 1,869 (#4251), `ZV`
1,854 (#4252), `ZU` 1,856 (#4253), `ZVU` 1,857 and 1,860 at two seeds (#4254, #4255); **`ZUQ` placed in 1,848
(#4256, estimate 18,153)**. One netlist at two seeds differs by 3 LABs, so a single failed run is good to about 4:
the restructuring step is real, `V` and `U` each help and the runs cannot tell them apart. `ZUQ` is the setting
the full card first placed with; `Y` and `A` add to it. None of the letters is a default of `Z` yet: a card that
ships with them should make them the default first, so that its seed string says less.

## Small memories read in the clock after their write (`rwtimed.txt`)

A memory in logic cells (MLAB) that is read without a clock can hand a word on in the clock after its write. Where the RTL
says `no_rw_check`, Quartus gives the cells the mode "Dont Care", and then neither the fitter nor the timing analyzer looks
at the way write clock, stored word, read, register. On #4517's fit (`quartus_sta`, both slow corners) no path starts at any of
the 1,150 stored bits. Where the RTL never uses a word in the clock after its write this does not matter. Where it does, the
room for the cell is a clock less the way from the cell's output:

| memory | way from its output | left for write and read |
|---|---|---|
| `sys_timers` `mem`: an entry is read, changed and written back in every clock | 10.6 ns | 4.05 ns with skew and margin counted |
| `nds_vram` `q_meta`: a word that comes into the empty buffer is looked up in the next clock | 10.3 ns | about 4.4 ns |

The data sheet gives such a read 240 MHz (4.17 ns for a whole cycle) at our speed grade. The other memories that are read this way have
4.9 ns or more. `rwtimed.py` gives the cells of the memories in `rwtimed.txt` the mode "Constrained Dont Care": the same function,
and the way is timed. It is one setting of the cells; the read-back (`rtcheck.py`) compares it with the rest. The route ends with
what Quartus says about these paths on the netlist (lines `RWT` in summary.txt; `rwtimed_sta.log` has the longest ones).

## After a fit

`fitcmp.py NORMAL.fit.rpt NETLIST.fit.rpt NORMAL.sta.rpt NETLIST.sta.rpt NORMAL.fit.log NETLIST.fit.log` compares
a netlist-route fit with a normal fit of the same source and seed, and must print PASS before a netlist-route
build goes on a Pocket. A card that fits only through the route has no normal fit of its own: compare it with
the last card that fits normally, same seed number, and add `--other-card`; what follows from the source (the
set of memories, totals, DSP blocks, guide counts, synchronizer chains) is then reported and not judged, and
the pins, I/O, PLLs, global signals, device options, clocks and unconstrained ports must still be the same. For
such a card the comparisons of the two flows on the same source are the build's own, at synthesis: the read-back
check, the pin view and the constraints view.

- **Pins** (`pincmp.py`, run from there): every pin's drive as the fitter built it (open drain, tri-state, output
  enable, registers in the pin, standard, strength, termination, pull-up, bus hold).
- **Must be the same**: fitter settings, ignored assignments, I/O banks, every package pin (unused ones too), I/O
  warnings and rules, PLL usage, global signals, device options, the totals of M10K, MLAB bits, block bits, DSP
  blocks, PLLs and pins, and per memory its mode, clocking, sizes, input registers, read-during-write modes,
  init file and whether it is built from M10K or MLAB. From the timing reports: the clocks, the unconstrained
  ports and the synchronizer summary of every corner.
- **Reported, not judged**: what the fitter decides for itself (which bit slices share an M10K block, registers
  it packs into RAM, DSP blocks and pins for timing, duplicates, delay chains) and one label (a memory's "Type"
  reads AUTO in a normal build and the block type in a netlist build; what it is built from is compared).
- **Synchronizer markings**: the source marks 14 registers as synchronizers with an HDL attribute. A netlist
  cannot carry attributes (the reader rejects them), so the route re-issues them as project assignments, and the
  fitter lists those as ignored for a netlist register. `fitcmp.py` accepts exactly that, and only with the
  timing reports given and their synchronizer summaries the same (on the card: 138 chains found, none
  "specified", in both flows: the marking has no effect on the analysis in the normal flow either).
- **Fitter guides** (with the two fit logs): the constraint file's fitter-only guides print how many registers
  they match ("N -> M"). The counts include the fitter's duplicate registers and so differ by a few; a guide
  that matches nothing where the normal fit's matches something, or falls short by more than a quarter and more
  than 8, is a difference. On #4233 / #4242 it names the seven guides of step 8; on two normal fits, none.

**Too much logic, or one long wire?** (`longwires.py`, 2026-12-22.) The usual wire on a worst path takes 0.9 ns and 0.11 for each
row or column between its two cells. In some fits one wire takes 2.4 to 4.6 ns more than that, though not all of the wiring
is in use (62 % on average and 75 to 77 % at the fullest place in #4318 and #4321). It can be all that makes a fit fail:

| fit | failing paths at 85C | of them with one such wire | worst slack | with that wire at the usual delay | the wires |
| --- | ---: | ---: | ---: | ---: | --- |
| #4258 | 4 | 4 | -2.324 | 2.223 | three outputs of a geometry RAM -> `g_a4.al`; `Add28` -> `temp_wb` |
| #4266 | 4 | 3 | -0.291 | -0.001 | the same RAM -> `g_a4.al[4]`; an instruction cache RAM -> `i_rdata[26]` |
| #4317 | 18 | 0 | -0.532 | -0.532 | |
| #4318 | 38 | 2 | -0.537 | -0.537 | `Add28` -> `temp_wb`, `temp_base` |
| #4321 | 49 | 30 | -1.286 | -0.322 | an output of the ARM7's data tag RAM -> `dc_hit~1`, 4.35 ns over two cells |

In #4318 and #4321 this is not delay the router added for hold: the fit report lists the 100 paths with most of that, down to
2.5 and 2.9 ns, and these are not among them. Two of the nets (`g_a4.al[4]`'s and `Add28~117`) are in two fits each, with
other placements, so chance alone is not the reason either.
Seed letter `J` sets the router's timing effort to MAXIMUM and nothing else, so it costs no room; whether it removes such wires
is for a fit to show. `q` sets it too, but with register duplication, which did not fit (#475).

The first pair (#4233 normal, #4242 netlist route, seed 3asR, before the pin fix): everything in the second group
the same, the four "TRI Primitive" pins the only difference. What the reports do not show is which registers the
fitter's own guides matched: that is step 8 above, at synthesis (post-fit the counts in the fit log differ by
the fitter's duplicate registers, so they cannot be compared one for one).

What else only a fit and hardware can show:

- **Timing**: logic depth never grows (inputs are only removed, merges keep the shallowest net), but fan-out and
  placement change; the fit decides. #4242: PASS, worst slack +0.090 ns.
- **Room**: #4242 needs 17,495 ALMs where #4233 needs 18,026 (-531), with 1,840 against 1,847 LABs; the synthesis
  estimate had said -288. Of the 531, 125 are ALMs not used in the final placement and 383 are the fitter's
  larger estimate of what denser packing would still recover (901 against 518): with room to spare it did not
  pack tighter, so a build that needs the room has to bear that part out.
- RAM contents come from the same `.mif` files the normal synthesis wrote (copied to `mif/`).
- The hierarchy survives (Quartus rebuilds it from the cell names), so the per-entity tables of the synthesis
  and fit reports still work; `map.log` and the map report are then the netlist's, and the RTL synthesis's are
  kept as `netopt/map_rtl.log` and `netopt/map_rtl.rpt`.
- The wiring of the PLL reconfiguration block's shift-enable lines to the output counters is chosen anew by
  every synthesis run (two normal compiles differ in it too) and is not compared.

## Putting the route on a card

`tools/netopt/onto.sh CARD_REF NEW_BRANCH` makes one commit on top of any card commit that adds `tools/netopt`
and the route's hooks in `scripts/build_ds.sh` (a three-way merge of that one file) and nothing else, and prints
its SHA. Gate it with `prequeue.py SHA --base CARD_REF --accept-growth '...'` and `SEED=1asRZ` (the receipt's
estimate is then the route's), queue it with a seed that has the letter `Z`. A second branch name gives a second
commit of the same tree for the `ZY` receipt.

The tools are plain Python 3 with no modules beyond the standard library, and give the same netlist on every
machine (`PYTHONHASHSEED=0` is set by `run.sh`; the random patterns come from Python's own generator with fixed
seeds). Fit #4246 stopped in its first step on the Laptop because `feq.py` then used numpy, which that node does
not have.

**Fitter effort (seed letter `H`): use it with `D`.** Quartus's default is Auto Fit, which leaves optimizations out once it expects
the timing to be met. The full card never gave it a reason to until the splitter (`D`) made room: #4317, #4318, #4321 and #4327
report "No optimizations were skipped", while #4332, #4333, #4335 and #4338 report "Optimizations that may affect the design's timing
were skipped", and three of these four missed by 0.3 to 0.45 ns at slow 0C. `H` sets `FITTER_EFFORT "STANDARD FIT"`,
the highest effort always; by Intel's description Auto Fit does the same work on a design it finds hard, so such a fit compares
with the four before `D`. (The other way, `FITTER_AUTO_EFFORT_DESIRED_SLACK_MARGIN`, moves the point where Auto Fit gives up
by a margin somebody has to guess.) It changes no logic. On an older source it gave nothing: #2982 and #2983 with it, -0.087 and -0.401,
against #2978 and #2979, -0.077 and -0.368.

## Cost

About 15 minutes on top of synthesis (two passes with 4 processes, the second synthesis, two read-backs), under
3 GB of memory. `NETOPT_ITER` (2) and `NETOPT_WORKERS` (4) set passes and processes; `NETOPT_RESUB=0` turns
resubstitution off, `NETOPT_RESTRUCT=0` the restructuring step (`NETOPT_ABSORB=0`, `NETOPT_SHARE=0`, `NETOPT_REUSE=0` its parts), `NETOPT_WINDOW` sets the window (levels down, levels up, three cell caps, BDD node limit).
`NETOPT_ITER=0` runs the route with no optimization at all (the netlist as exported, read back and checked): a
test of the route itself.

## The store of proven netlists and the clocks' order (2026-12-22)

- Fit #4284 (0.6.0, dc611a19b) stopped at the constraints view although nothing was wrong: `all_clocks` listed two PLL outputs
  (general[4], 29.835 ns, and general[7], 7.458 ns) the other way round after the netlist's synthesis. `sdcview.py` now compares
  the clock lines sorted. On #4284's own netlist: 43,572 registers and 174 constraint and clock lines the same, PASS. Caught, on
  the same data: a changed period, another source, a missing clock, one clock twice, a constraint that lost a register that still
  exists, and two constraints in the other order.
- The passes and their proofs take two hours on a busy machine and don't depend on the fitter seed. `run.sh` keeps each proven
  step's result in `~/.cache/nds-netopt-steps/<key>` (the 200 newest), and a build takes it from there when the step and every
  step before it have the same input netlist, tools, settings and constraints: a second seed skips all of them (half a minute),
  and a change to the last steps repeats only those. Two builds at the same time share the work: the second waits for the first
  at each step. Every check after the passes (read-back, pins, constraints view) runs in each build. `NETOPT_STORE=0` leaves it
  out, and a run for `mutants.py` needs that (the mutants read files that only a computed step leaves).
  Tested without Quartus on the two exports of #4284 and #4285 (the same netlist, its wires declared in another order): the
  second run takes every step from the first and ends with the same cells and names; a damaged file (zstd's checksum) repeats
  that one step; another setting repeats from the step that reads it on; one table bit, two exchanged inputs or one inverted
  name in the netlist give another key. The release line (db4aa5191) has the coordinator's simpler form: one entry for all
  passes together, in `~/.cache/nds-netopt`.
