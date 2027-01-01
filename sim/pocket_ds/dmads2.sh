#!/bin/bash
# sw/tests/dmads2 in the whole core: the DMA rows of the second DS trip. sim/pocket_ds/dmads2.sh OUT PARAMS...   PARAMS: "card" or NAME=V[,NAME=V...]
# Then: sim/pocket_ds/dmads2.py DSDIR OUT/*.log
ROM=build/ds-tests/dmads2.nds PLUS=wwatch=23e0000,noclear FRAMES=${FRAMES:-220} exec "$(dirname "$0")/mainfill.sh" "${@/#card/off}"
