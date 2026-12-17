# Two-bank raster context service (experimental)

The opt-in front replaces the header, primary-record, edge-parameter and
paired-attribute stores with two independent40-bit SDP banks at SYS. It keeps
all fields, slots, edge pipelines, handshakes and observable cycles. It also
owns one current stage1 record instead of the old two-entry kept-result array.
The source budget includes the header buffer, read caches, tags and forwarding.

Qualification and exact limitations are in
[the result packet](../../../docs/results/raster-context-service-20261116/README.md).
Production RTL is unchanged. Native area/RAM/timing and full-chip fit remain
unmeasured. Default `CONTEXT_STORE=0` selects the exact old branches.

`seal.py`, `prepare.py`, `prepare_gate.py`, `run_gate.py` describe the bounded
experiment on exact placed3720 sources. They use the retained scene fixture
identified in `gate-adaptation.json`; the evidence archive includes every input.
Preparation refuses to overwrite the frozen experiment, and the runner refuses
an implicit retry. Use the read-only packet verifier for review; no repeated
renderer run or native fit is requested by that verifier.

`directed.sv` is the supplementary header/item/final/handoff/coalescing/reset
port oracle. It uses the same frozen helper as the complete renderer gate.
