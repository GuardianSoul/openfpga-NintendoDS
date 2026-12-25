# A finished fit's cell places for a slightly changed netlist (seed letter `o`)

A small change of the RTL changes a few dozen inputs of the finished netlist (the short route, `tools/netopt/README.md`), but the fitter draws
all places anew, and at 99.7 % of the LABs few draws meet the timing. With `o` every cell that a finished, kept fit has under the same name keeps
the place it has there. Only the new cells are placed, and the routing follows with the guides of the letters `g`.

| File | |
|---|---|
| `kept` | the folder of the finished fit, and the SHA-256 of the files that were looked at |
| `places.sh` | `take`: lets `quartus_cdb --back_annotate=lc` write the places out, in a copy of the folder; `again`: the fitter refused a LAB or an ALM, so cells of it are freed; `check`: after the fit, how many cells are where they were |
| `places.py` | which cells keep their place: same name and kind, a place of that kind (a register packed into a DSP block has none of its own), the same clock, clear, enable and load signals (a LAB's registers share these), the same carry chain |

A LAB has 46 lines for signals. Some LABs of the finished fit keep to that only with register copies that the fitter made there, and it refuses such
a LAB without them: #4528, the first try, ended with 47 of 46 lines in one LAB. The first cure counted every signal that a LAB's cells read (56 for
that LAB) and freed 940 cells in 428 LABs. Too many: #4535's fitter took every LAB and every ALM, and then needed 1,872 of the 1,848 LABs. So the count
is closer to the fitter's now: a line for each signal from outside, and one for each that is made in one half of the LAB and read in the other (38 + 9
= 47 for that LAB; at most 50 in the 1,843 legal LABs of #4517). LABs without a cell of the fitter's own and with the same signals as in the finished
fit stay as they are; in the others cells are freed down to 44 lines: 127 cells in 57 LABs.

`build_ds.sh` calls it between synthesis and fit. If the fitter refuses a LAB or an ALM all the same, the cells that it names are freed (of an ALM
first its registers, because freeing one adder cell frees its whole chain) and it starts again, at most 12 times; a refusal comes after 2 to 4
minutes. If it needs too many LABs in all, the LABs that hold the least are freed, 3 for each one too many and 5 more. If the places can't be read or the 12 tries are
used up, the build ends there: without the places it would only repeat another one. `result.txt` has the outcome in lines that begin with `PLACES`.

The netlist, its proofs and every check after the fit are the same with and without the letter: places are a setting for the fitter alone.

Quartus lists a cell once for each of its outputs, under names that are not always the netlist's, and the fitter leaves out a line whose name it
does not know, without an error ("Ignored Assignments" in its report). So each cell's place is written under every name that the list has for it and
under its own. Two tries failed on this: #4528's settings had 601 of 4,162 memory slices and none of the small memories (listed by the name of an
output net alone), #4531's lost 1,706 adder cells whose sum goes straight into the register beside them (listed as `Add18~1_I`, `Add18~1_ICOMBOUT`,
`Add18~2`, but not as `Add18~1`). Half of a chain was tied then and the other half was not, and the fitter refused 17 ALMs, then one, then a last one.

Tried with stand-ins for Quartus on the netlists of NDSPlay086 and NDSPlay087, with Quartus' own list of places from #4528: 51,019 cells keep their
place (18,354 of 20,622 registers, 27,287 of 27,603 logic cells, all 1,150 cells of the small memories, all 4,162 memory slices and all 66 DSP
blocks), each at the place that the list has for its name. Of the registers without one 1,293 are inside DSP blocks and 919 in memories and pins; 75
cells are new, 37 gone, 13 registers of `nds_save_read` have other control signals. The real refusals of #4528, #4531 and #4535 each free what they
name; the same refusal twice, one without a name, a failing `quartus_cdb` and a missing folder each end the build.
