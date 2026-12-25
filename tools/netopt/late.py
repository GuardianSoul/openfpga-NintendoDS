"""late.py: which registers end the paths the fitter has trouble with, from an estimate of the delays before the fit.
at[net] is an estimate in ns of when a net is ready after its clock edge. The delays are those the timing reports of
placed fits show on this device (Cyclone V, speed grade 8, 1100 mV 85C; #4266, #4268, #4317, #4318): a logic cell by input
pin, the latest input on the fastest pin; a carry chain by its way in, per bit and its way out; a wire by its fan-out,
the average on paths that were critical; a block's output with its first wire. need[register] adds the wire and the
setup of each input that is not constant and takes the latest.
A register is fixed when it is late for its clock, or when a path into it starts at another clock or the other edge (it
then has less than a period, or a constraint of its own). Late is more than LIMIT times the estimate that one register
in a hundred of that clock exceeds, for clk_sys about 10.5 ns of its 14.9.
Checked against the slack of the 6,000 worst endpoints of clk_sys in each of five placed fits (tools/netopt/README.md): of
the registers that had less than 0.6 ns in one of them, 96 % have more than that estimate."""
import os, math, collections
from nl import DIN, LOUT, LC, CONST
PIN = (.10, .29, .50, .55, .66, .69, .69)
CARRY_IN, CARRY_BIT, CARRY_OUT = 1.0, .03, .40
BLOCK = {'cyclonev_ram_block': 5.0, 'cyclonev_mlab_cell': 2.2, 'cyclonev_mac': 4.5}
SETUP = {'d': .31, 'asdata': .72, 'sload': 1.07, 'sclr': 1.07, 'ena': 1.0}
LIMIT = float(os.environ.get('NETOPT_LATE', '0.6'))
class Late:
    def __init__(self, N):
        self.N = N; self.out = {}; self.at = {}; self.start = {}; self.clocks = collections.defaultdict(set)
        for n, c in N.cells.items():
            t = c['type']
            if t == LC: continue
            P = c['ports']
            if t == 'dffeas':
                self.start[P['q'][0]] = frozenset([self.clock(P['clk'][0])]) if 'clk' in P else frozenset(['?']); continue
            outs = [x for p, ss in P.items() if 'dataout' in p or p.startswith('result') for x in ss]
            ck = frozenset(self.clock(x) for p, ss in P.items() if p.startswith('clk') and 'clkena' not in p for x in ss) or frozenset(['?'])
            for x in outs: self.at[x] = BLOCK.get(t, 0.0); self.start[x] = ck
        for b in list(N.drv): self.ready(b)
        self.need = {}; self.ck = {}
        for n, c in N.cells.items():
            if c['type'] != 'dffeas' or 'clk' not in c['ports']: continue
            self.ck[n] = self.clock(c['ports']['clk'][0]); self.need[n] = max(self.pins(n).values(), default=0.0)
        by = collections.defaultdict(list)
        for n, v in self.need.items(): by[self.ck[n]].append(v)
        self.limit = {k: LIMIT * sorted(v)[-1 - len(v) // 100] for k, v in by.items()}
    def clock(self, s): b, i = self.N.res(s); return b, bool(i)
    def wire(self, b):
        """the wire from net b to one of its readers; a block's first wire is in its output's time"""
        if b in CONST: return 0.0
        n = len(self.N.rd.get(b, ())); d = self.N.drv.get(b)
        return 0.0 if d is None and b in self.at and self.at[b] > 0 else .60 if n <= 1 else .85 + .12 * math.log2(n)
    def of(self, b): return self.at.get(b, 0.0)
    def starts(self, b): return frozenset() if b in CONST else self.start.get(b, frozenset(['?']))
    def ready(self, b0):
        N = self.N; at = self.at; stk = [b0]
        while stk:
            x = stk[-1]
            if x in at: stk.pop(); continue
            d = N.drv.get(x)
            if d is None: at[x] = 0.0; stk.pop(); continue
            P = N.cells[d[0]]['ports']; ins = [(p, N.res(s)[0]) for p, ss in P.items() if p not in LOUT for s in ss]; need = [i for p, i in ins if i not in at and i in N.drv]
            if need: stk.extend(need); continue
            if N.pure(d[0]): at[x] = self.cell([i for p, i in ins])
            else:
                o = d[1]; t = 0.0
                for p, i in ins:
                    if i in CONST: continue
                    if p in ('cin', 'sharein'): v = self.of(i) + (CARRY_BIT if o in ('cout', 'shareout') else CARRY_OUT)
                    else: v = self.of(i) + self.wire(i) + (CARRY_IN if o in ('cout', 'shareout') else CARRY_IN + CARRY_OUT)
                    t = max(t, v)
                at[x] = t
            self.start[x] = frozenset().union(*(self.starts(i) for p, i in ins)); stk.pop()
    def cell(self, nets):
        """when a plain cell over these nets is ready"""
        return max((t + PIN[min(k, 6)] for k, t in enumerate(sorted((self.of(b) + self.wire(b) for b in nets if b not in CONST), reverse=True))), default=0.0)
    def pins(self, n):
        """{input: when its net is there, setup included} of a register, constants left out"""
        P = self.N.cells[n]['ports']; out = {}
        for p, s in SETUP.items():
            if p not in P: continue
            b = self.N.res(P[p][0])[0]
            if b not in CONST: out[p] = self.of(b) + s + (0.0 if p == 'd' and b in self.N.drv and len(self.N.rd.get(b, ())) == 1 else self.wire(b))
        return out
    def foreign(self, n):
        """whether a path into the register starts at another clock, at the other edge or at a pin"""
        P = self.N.cells[n]['ports']
        return any(not self.starts(self.N.res(P[p][0])[0]) <= {self.ck[n]} for p in SETUP if p in P)
    def fixed(self, n): return n not in self.ck or self.need[n] > self.limit[self.ck[n]] or self.foreign(n)
    def control(self, b, at, ck):
        """whether net b (None: a new one), ready at `at`, is early enough to be a control of registers of clock ck"""
        return at + (1.3 if b is None else self.wire(b)) + SETUP['sload'] <= self.limit[ck]
