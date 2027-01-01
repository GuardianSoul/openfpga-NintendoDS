"""Microcode assembler for the geometry engine (docs/geometry-engine.md).

The microcode is written in Python (ucode.py) as instructions built from
field helpers:

    I(ra(POS + 1), mac("ADD", "QA", "QB"), rb(CLIP + 4, 1))

Every helper returns a dict of fields; I() merges them, checking that no
field is set twice to different values. Code is laid out in blocks: org()
starts a block at a fixed address (the handler table, the reset entry), the
last block holds everything else. Labels are resolved after layout.

Pipeline latencies (isa.py) are checked over the control-flow graph; where
a reader comes too early, NOPs are inserted before it. A NOP passes R
through (R = R), so a forwarded R survives padding. Instructions in a
fixed-address table block cannot be padded; a hazard there is an error.

Hazards checked (writer -> reader, minimum distance):
  register file write -> read of the same word (or any word, if either side
      is indexed) ........................................ 3
  accumulator (MAC) -> ACCX operand or divider start ...... 3
  accumulator -> A63/AZ/NFIT conditions ................... 5
  ALU flags -> Z/N/C/LT conditions ........................ 2
  divider start -> DBUSY condition ........................ 2
  PUSHH/PUSHV -> OBUSY condition, O0..O3 writes ........... 3
  MRES -> MREQ condition .................................. 3
  USORT: RB -> SBL/SCT operand or COMMIT, RP -> SYB ......... 2
  USORT: RP -> SNX (registered after the RAM) .............. 3
SETX, LCR and BIT read R at issue, which is the result of the instruction
two before; the instruction just before them must pass R (a NOP), so that
padding keeps the value. An R operand (stage O) is the result of the
instruction just before.
"""
import os
import isa

_A = isa.offsets(isa.SLICE_A)
_B = isa.offsets(isa.SLICE_B_IMM)   # encode() packs the 24-bit immediate; emit() stores its index
E = {k: {n: i for i, n in enumerate(v)} for k, v in isa.ENUMS.items()}
SMOP = {n: i for i, n in enumerate(isa.SM)}

LAT_RF, LAT_ACC, LAT_ACCF, LAT_FL, LAT_DIV, LAT_PO, LAT_MR, LAT_SM = 3, 3, 5, 2, 2, 3, 3, 2
PARAM_BASE = 0x080                     # gpu3d_gxeng.sv PARAM


class Ins:
    def __init__(self, fields, where, pad=True, scope=None, xr=None):
        self.f = fields
        self.where = where
        self.pad = pad                 # NOPs may be inserted before it
        self.labels = []
        self.scope = scope             # nh() ignores pending writes of the same scope
        self.xr = xr or {}             # index register -> (lo, hi): the values it can hold


def _nop_fields():
    return {"xs": E["XS"]["R"], "aop": E["AOP"]["PASSX"]}


def _is_nop(f):
    keys = set(f) - {"xs", "aop", "ys"}
    return not keys and f.get("xs") == E["XS"]["R"] and f.get("aop") == E["AOP"]["PASSX"]


def _passes_r(f):
    """the instruction's result is R itself, with no other effect on R's users"""
    return f.get("xs", 0) == E["XS"]["R"] and f.get("aop", 0) == E["AOP"]["PASSX"]


class Prog:
    ALU = ("aop", "xs", "ys")          # an instruction with none of these fields passes R through
    nop_fields = staticmethod(_nop_fields)
    passes_r = staticmethod(_passes_r)

    def __init__(self):
        self.entries = list(range(0, 39))      # where a DISP enters handler 0, 1, ... (check)
        self.blocks = []               # [addr, [Ins]]
        self.cur = None
        self.pending_labels = []
        self.labels = {}
        self.fixed = False
        self.scope = None
        self.xr = {}
        self.precise_ret = False       # a RET returns only to the call sites of routines that reach it

    def org(self, a, fixed=True):
        self.cur = [a, [], fixed]
        self.blocks.append(self.cur)

    def label(self, name):
        if name in self.labels or name in self.pending_labels:
            raise ValueError(f"label {name} twice")
        self.pending_labels.append(name)

    def ins(self, *parts, where=""):
        f = {}
        for p in parts:
            for k, v in p.items():
                if k in f and f[k] != v:
                    raise ValueError(f"{where}: field {k} set to {f[k]} and {v}")
                f[k] = v
        if not any(k in f for k in self.ALU):
            f.update(self.nop_fields())    # no ALU operation: pass R through
        it = Ins(f, where, pad=not self.cur[2], scope=self.scope, xr=dict(self.xr))
        it.labels = self.pending_labels
        self.pending_labels = []
        self.cur[1].append(it)

    # ------------------------------------------------------------ layout
    def layout(self):
        self.addr = {}
        self.labels = {}
        seq = []
        for a, ins, _ in self.blocks:
            for i, it in enumerate(ins):
                if a + i in self.addr.values():
                    raise ValueError(f"address {a + i:#x} used twice ({it.where})")
                self.addr[id(it)] = a + i
                for l in it.labels:
                    self.labels[l] = a + i
                seq.append(it)
        self.at = {self.addr[id(it)]: it for it in seq}
        return seq

    def resolve(self, v):
        if isinstance(v, str):
            if v not in self.labels:
                raise ValueError(f"undefined label {v}")
            return self.labels[v]
        return v

    # ------------------------------------------------------------ hazards
    def succ(self, a, it, ret_sites, table):
        f = it.f
        nx = f.get("nx", 0)
        n = E["NX"]
        s = []
        if nx in (n["NEXT"], n["JC"], n["JNC"], n["DJNZ"]):
            s.append(a + 1)
        if nx in (n["JMP"], n["JC"], n["JNC"], n["CALL"], n["DJNZ"]):
            s.append(self.resolve(f["tgt"]))
        if nx == n["RET"]:
            s += ret_sites.get(a, []) if isinstance(ret_sites, dict) else ret_sites
        if nx == n["DISP"]:
            s += table + [self.resolve(f["tgt"])] + [self.resolve(l) for l in DISP_ENTRY]
        return [x for x in s if x in self.at]

    @staticmethod
    def rf_key(addr, x, xr, n=1):
        """("RF", lo, hi): the words an access can touch"""
        if not x:
            return ("RF", addr, addr + n)
        if x in xr:
            lo, hi = xr[x]
            return ("RF", lo + addr, hi + addr + n - 1)
        return ("RF", 0, 4096)

    @classmethod
    def effects(cls, it):
        """(reads, writes): reads are resource keys; writes are (key, latency)"""
        f, xr = it.f, it.xr
        reads, writes = [], []
        xs, ys = f.get("xs", 0), f.get("ys", 0)
        acc = f.get("acc", 0)
        nop = f.get("aop") == E["AOP"]["PASSX"] and xs == E["XS"]["R"]
        usesA = (xs == E["XS"]["QA"] and not nop) or (acc and f.get("ma", 0) == E["MA"]["QA"])
        usesB = (ys == E["YS"]["QB"] and not nop) or (acc and f.get("mb", 0) == E["MB"]["QB"]) or \
            (f.get("div", 0) and ys == E["YS"]["QB"])
        if f.get("xop") == E["X"]["SETXI"]:
            usesA = False
        if usesA:
            reads.append(cls.rf_key(f.get("ra", 0), f.get("rax", 0), xr))
        if usesB:
            reads.append(cls.rf_key(f.get("rb", 0), f.get("rbx", 0), xr))
        if xs == E["XS"]["ACCX"] or f.get("div", 0):
            reads.append(("ACC",))
        smop = f.get("xsh") if f.get("out", 0) == E["O"]["KEY"] else None
        if "ATR" in E["XS"] and xs == E["XS"]["ATR"] and f.get("xsh") == PU_XSH:
            # PU joins the result directly, like the sort RAM read data.
            assert f.get("aop") == E["AOP"]["PASSX"], "PU register reads only with PASSX"
        elif "ATR" in E["XS"] and xs == E["XS"]["ATR"]:
            # FF: an attribute latch, written with its register-file word (no later than the word itself)
            assert smop is None, "ATR uses the xsh field"
            reads.append(cls.rf_key(ATR_ADDR[f["xsh"]], 0, xr))
        vacc = "VLD" in E["ACC"] and acc in (E["ACC"]["VLD"], E["ACC"]["VADD"], E["ACC"]["VLDT"]) or VM_OWN and acc == E["ACC"]["VLDN"]
        if "VXR" in E["XS"] and xs == E["XS"]["VXR"]:
            assert smop is None, "VXR uses the xsh field"
            reads.append(("VACC",))
        if vacc:
            for a in VM_ADDR:                                       # the lanes' copies, written with the words
                reads.append(cls.rf_key(a, 0, xr))
            if f.get("mb") == E["MB"]["MB3"]:
                for a in CURV_ADDR:
                    reads.append(cls.rf_key(a, 0, xr))
        if xs in (E["XS"]["SBL"], E["XS"]["SYB"]):
            # gpu3d_gxeng: SBL and SYB join R at the result select, past the ALU (#677)
            assert f.get("aop", 0) == E["AOP"]["PASSX"], "SBL/SYB only with PASSX"
        if xs == E["XS"]["SCT"]:
            assert f.get("aop", 0) in (E["AOP"]["ADD"], E["AOP"]["SUB"]), "SCT only with ADD or SUB"
        if xs in (E["XS"]["SBL"], E["XS"]["SCT"]) or smop == SMOP["COMMIT"]:
            reads.append(("SB",))
        if xs == E["XS"]["SYB"]:
            reads.append(("SP",))
        if xs == E["XS"]["SNX"]:
            reads.append(("SPN",))             # SNX: a register after nx_q (gpu3d_gxeng, timing): one more
        c = f.get("cond")
        nx = f.get("nx", 0)
        if nx in (E["NX"]["JC"], E["NX"]["JNC"]) and c is not None:
            if c in (E["C"]["Z"], E["C"]["N"], E["C"]["C"], E["C"]["LT"]):
                reads.append(("FL",))
            if c in (E["C"]["A63"], E["C"]["AZ"], E["C"]["NFIT"]):
                reads.append(("ACCF",))
            if c == E["C"]["DBUSY"]:
                reads.append(("DIV",))
            if c == E["C"]["OBUSY"]:
                reads.append(("PO",))
            if c == E["C"]["MREQ"]:
                reads.append(("MR",))
        if f.get("out", 0) in (E["O"]["O0"], E["O"]["O1"], E["O"]["O2"], E["O"]["O3"]):
            reads.append(("PO",))
        if f.get("we"):
            writes.append((cls.rf_key(f.get("wa", 0), f.get("wx", 0), xr), LAT_RF))
        if nx == E["NX"]["DISP"]:
            writes.append((("RF", PARAM_BASE, PARAM_BASE + 32), LAT_RF))     # a collected parameter
        if acc and vacc and VM_OWN:                        # M32: the lanes alone
            writes.append((("VACC",), LAT_ACC))
        elif acc and vacc:
            writes.append((("VACC",), LAT_ACC))
            writes.append((("ACC",), LAT_ACC))         # lane 0 is the scalar MAC's accumulator
            writes.append((("ACCF",), LAT_ACCF))
        elif acc:
            writes.append((("ACC",), LAT_ACC))
            writes.append((("ACCF",), LAT_ACCF))
        if f.get("fl"):
            writes.append((("FL",), LAT_FL))
        if f.get("div", 0):
            writes.append((("DIV",), LAT_DIV))
        if f.get("out", 0) in (E["O"]["PUSHH"], E["O"]["PUSHV"]):
            writes.append((("PO",), LAT_PO))
        if f.get("out", 0) == E["O"]["MRES"]:
            writes.append((("MR",), LAT_MR))
        if smop == SMOP["RB"]:
            writes.append((("SB",), LAT_SM))
        if smop == SMOP["RP"]:
            writes.append((("SP",), LAT_SM))
            writes.append((("SPN",), LAT_SM + 1))
        return reads, writes

    @staticmethod
    def conflict(r, w):
        if r[0] != w[0]:
            return False
        if r[0] != "RF":
            return True
        return r[1] < w[2] and w[1] < r[2]

    def check(self):
        """returns {addr: nops needed before it}"""
        table = self.entries
        ret_sites = []
        for a, it in self.at.items():
            if it.f.get("nx", 0) == E["NX"]["CALL"]:
                ret_sites.append(a + 1)
        if self.precise_ret:
            # the RETs each call target reaches without entering another call (a nested call continues
            # at its return site); each RET returns to the sites of the calls that reach it
            rs = {}
            for c in [a for a, it in self.at.items() if it.f.get("nx", 0) == E["NX"]["CALL"]]:
                t = self.resolve(self.at[c].f["tgt"])
                seen, work = set(), [t]
                while work:
                    a = work.pop()
                    if a in seen or a not in self.at:
                        continue
                    seen.add(a)
                    it = self.at[a]
                    nx = it.f.get("nx", 0)
                    if nx == E["NX"]["RET"]:
                        rs.setdefault(a, []).append(c + 1)
                    elif nx == E["NX"]["CALL"]:
                        work.append(a + 1)
                    else:
                        work += self.succ(a, it, [], table)
            ret_sites = rs
        state = {a: None for a in self.at}
        entry = self.resolve("RESET")
        state[entry] = {}
        work = [entry]
        need = {}
        while work:
            a = work.pop()
            st = state[a]
            it = self.at[a]
            reads, writes = self.effects(it)
            nh = it.f.get("nh")
            worst = 0
            for r in reads:
                for (wk, sc), rem in st.items():
                    if rem > 0 and self.conflict(r, wk):
                        if nh and sc is not None and sc == it.scope:
                            continue
                        worst = max(worst, rem)
            if worst:
                need[a] = max(need.get(a, 0), worst)
            # after issue (as if padded)
            nst = {k: rem - 1 - worst for k, rem in st.items() if rem - 1 - worst > 0}
            for wk, lat in writes:
                k = (wk, it.scope)
                nst[k] = max(nst.get(k, 0), lat - 1)
            for s_ in self.succ(a, it, ret_sites, table):
                old = state[s_]
                if old is None:
                    state[s_] = dict(nst)
                    work.append(s_)
                else:
                    merged = dict(old)
                    ch = False
                    for k, rem in nst.items():
                        if rem > merged.get(k, 0):
                            merged[k] = rem
                            ch = True
                    if ch:
                        state[s_] = merged
                        work.append(s_)
        self.reached = {a for a, s_ in state.items() if s_ is not None}
        return need

    def direct(self, roots):
        """roots ({address: label or address}) with the handlers entered at their first real word where the one in their table slot only jumps
        to it: a clock less for each, unless the hazard walk (check) then finds a word that would need one more before it"""
        self.assemble()
        nop = self.encode(Ins(_nop_fields(), "nop"))
        got = {}
        for r, k in roots.items():
            a = b = self.resolve(k)
            while a < 39 and b in self.at and self.at[b].f.get("nx", 0) == E["NX"]["JMP"]:
                x, y = self.encode(self.at[b])
                if (x & ~((((1 << _A["nx"][1]) - 1) << _A["nx"][0]) | (((1 << _A["tgt"][1]) - 1) << _A["tgt"][0])), y) != nop:
                    break
                b = self.resolve(self.at[b].f["tgt"])
            if b != a:
                self.entries[a] = b
                if self.check():
                    self.entries[a] = a
                else:
                    got[k] = b
        self.entries = list(range(0, 39))
        self.check()
        return {r: got.get(k, k) for r, k in roots.items()}, got

    def x_defined(self, roots, reset, conds):
        """(gpu3d_gxeng M32) every word a handler reaches reads an index register (1, 2; never 3) only after a word of the same handler set it, and
        tests no condition outside conds (codes). roots: the entries; a DISP ends a handler, reset is one by itself"""
        have, work, bad = {}, [(r, frozenset()) for r in roots], []
        while work:
            a, s = work.pop()
            if a in have and have[a] <= s:
                continue
            s = have[a] = have[a] & s if a in have else s
            it = self.at[a]
            f, nx = it.f, it.f.get("nx", 0)
            rd = {f.get(k, 0) for k in ("rax", "rbx", "wx")} - {0}
            x, k = f.get("xop", 0), f.get("xarg", 0) & 3
            if x == E["X"]["ADDX"]:
                rd.add(k)
            if rd - s or 3 in rd or x in (E["X"]["SETX"], E["X"]["SETXI"], E["X"]["ADDX"]) and k == 3 or x == E["X"]["MOVX"]:
                bad.append(f"{it.where} ({a:#x}): X{sorted(rd - s) or 3} read before it is set")
            if nx in (E["NX"]["JC"], E["NX"]["JNC"]) and f.get("cond", 0) not in conds:
                bad.append(f"{it.where} ({a:#x}): condition {isa.ENUMS['C'][f.get('cond', 0)]}")
            if x in (E["X"]["SETX"], E["X"]["SETXI"]):
                s = s | {k}
            if nx in (E["NX"]["DISP"], E["NX"]["RET"]):    # (behind a call the state is the caller's: what the routine sets is not counted)
                continue
            work += [(b, s) for b in self.succ(a, it, [], []) + ([a + 1] if nx == E["NX"]["CALL"] else [])]
        if bad:
            raise ValueError("M32's image: " + "; ".join(sorted(set(bad))[:20]))

    @staticmethod
    def reads_r_at_issue(f):
        return f.get("xop") in (E["X"]["SETX"], E["X"]["LCR"]) or \
            (f.get("nx") in (E["NX"]["JC"], E["NX"]["JNC"]) and f.get("cond") == E["C"]["BIT"])

    def assemble(self):
        for _ in range(50):
            self.layout()
            need = self.check()
            if not need:
                return
            for blk in self.blocks:
                a0, ins, fixed = blk
                out = []
                for i, it in enumerate(ins):
                    k = need.get(a0 + i, 0)
                    if k:
                        if fixed:
                            raise ValueError(f"{it.where}: hazard in a fixed block needs {k} NOPs")
                        if self.reads_r_at_issue(it.f) and i and not self.passes_r(ins[i - 1].f):
                            raise ValueError(f"{it.where}: padding would change the R it reads at issue")
                        pad = [Ins(self.nop_fields(), it.where + " (pad)") for _ in range(k)]
                        pad[0].labels, it.labels = it.labels, []
                        out += pad
                    out.append(it)
                blk[1] = out
        raise ValueError("hazard padding does not converge")

    # ------------------------------------------------------------ encoding
    def encode(self, it):
        a = b = 0
        f = dict(it.f)
        f.pop("nh", None)
        if f.get("nx") == E["NX"]["DISP"]:
            # DISP writes a collected parameter: R = P
            for k in ("we", "wa", "wx", "acc", "out", "div"):
                if f.get(k, 0):
                    raise ValueError(f"{it.where}: DISP cannot also use {k}")
            f["xs"] = E["XS"]["P"]
            f["aop"] = E["AOP"]["PASSX"]
        for k, v in f.items():
            v = self.resolve(v)
            if k in _A:
                o, w = _A[k]
                if v < 0 or v >= (1 << w):
                    raise ValueError(f"{it.where}: {k}={v} out of range")
                a |= v << o
            elif k in _B:
                o, w = _B[k]
                if k == "imm":
                    v &= (1 << w) - 1
                if v < 0 or v >= (1 << w):
                    raise ValueError(f"{it.where}: {k}={v} out of range")
                b |= v << o
            else:
                raise ValueError(f"{it.where}: unknown field {k}")
        return a, b

    # ------------------------------------------------------------ compact
    @staticmethod
    def flow(a):
        """a word's kind and target: GO (NEXT and JMP: one successor), or the nx name"""
        o, w = _A["nx"]
        nx = isa.ENUMS["NX"][(a >> o) & ((1 << w) - 1)]
        o, w = _A["tgt"]
        t = (a >> o) & ((1 << w) - 1)
        if nx in ("NEXT", "RET"):
            assert t == 0, "a target on a word that does not jump"
        return ("GO" if nx in ("NEXT", "JMP") else nx), t, nx

    @classmethod
    def succs(cls, a, p):
        """the addresses the word a at p itself names, in a fixed order (a RET's and a DISP's others are the hardware's)"""
        k, t, nx = cls.flow(a)
        if k == "GO":
            return (t,) if nx == "JMP" else (p + 1,)
        return {"JC": (t, p + 1), "JNC": (t, p + 1), "CALL": (t, p + 1), "DJNZ": (t, p + 1), "DISP": (t,), "RET": ()}[k]

    # conditions the engine only selects the next word with, whichever of JC and JNC tests them (the others start or
    # answer a unit in a JC's or a JNC's clock)
    PLAIN = ("Z", "N", "C", "LT", "BIT", "A63", "AZ", "NFIT", "DIRTY", "DSR", "PFIT", "PTF", "MFIT")

    @classmethod
    def compact(cls, words, roots, depth, own=()):
        """The words the hardware can reach, laid out again in depth addresses, equal ones once (docs/geom-area-2.md).
        words: (A, packed B) by address; roots: {address the hardware enters: the word's address in words}; own: the
        roots the hardware also compares upc with, which stay words of their own. Two words are equal when they do the
        same and go on to equal words (the coarsest such partition). A word that can fall through keeps its successor
        behind it (a second copy where two need the same one); a JMP costs no clock (every word names its successor), so
        a straight run may be cut anywhere. Returns the new words (None: unused) and {old address: new address};
        same_flow proves them"""
        NXT = (((1 << _A["nx"][1]) - 1) << _A["nx"][0]) | (((1 << _A["tgt"][1]) - 1) << _A["tgt"][0])
        live, work = set(), list(roots.values())
        while work:
            p = work.pop()
            if p not in live:
                live.add(p)
                work += cls.succs(words[p][0], p)
        own_old = {roots[r] for r in own}

        def number(keys):
            ids = {}
            return {p: ids.setdefault(k, len(ids)) for p, k in keys}, len(ids)
        c, n = number((p, (cls.flow(words[p][0])[0], words[p][0] & ~NXT, words[p][1], p if p in own_old else -1)) for p in sorted(live))
        while True:
            c, m = number((p, (c[p], tuple(c[q] for q in cls.succs(words[p][0], p)))) for p in sorted(live))
            if m == n:
                break
            n = m
        rep = {}
        for p in sorted(live):
            rep.setdefault(c[p], p)
        kind = {k: cls.flow(words[p][0])[0] for k, p in rep.items()}
        su = {k: tuple(c[q] for q in cls.succs(words[p][0], p)) for k, p in rep.items()}
        fixed = {r: c[p] for r, p in roots.items()}
        def fa_(a, f):
            return (a >> _A[f][0]) & ((1 << _A[f][1]) - 1)
        hard = [k for k in rep if kind[k] in ("JC", "JNC", "CALL", "DJNZ")]      # its fall-through behind it
        hards = set(hard)
        # nodes: a class, or a further copy of one (two words need it behind them, or it is a root's at its fixed address)
        prev, nxt = {}, {}
        rootc = set(fixed.values())

        # which word stands behind which: as many words as can be have one of their own (a matching: a two-way branch
        # on a plain condition may have either side behind it, JC and JNC exchanged), the others get a copy
        cd = {k: isa.ENUMS["C"][fa_(words[p][0], "cond")] for k, p in rep.items()}
        side = {k: [su[k][1], su[k][0]] if kind[k] in ("JC", "JNC") and cd[k] in cls.PLAIN else [su[k][1]] for k in hard}

        def match(k, seen):
            for f in side[k]:
                if f in rootc or f in seen:
                    continue
                q = k                                      # (no run may close on itself)
                while q in prev and q != f:
                    q = prev[q]
                if q == f:
                    continue
                seen.add(f)
                if f not in prev:
                    prev[f], nxt[k] = k, f
                    return True
                o = prev[f]
                del prev[f], nxt[o]
                if match(o, seen):
                    prev[f], nxt[k] = k, f
                    return True
                prev[f], nxt[o] = o, f
            return False
        node, copies = {k: k for k in rep}, 0
        for k in [k for k in hard if not match(k, set())]:
            while k is not None:                           # (a copy that can fall through needs its successor behind it too)
                f = min(side[node[k]], key=lambda f: f in hards)
                x = ("copy", copies)
                copies += 1
                node[x] = f
                prev[x], nxt[k] = k, x
                k = x if f in hards else None

        def head(k):
            while k in prev:
                k = prev[k]
            return k
        # a GO word's successor behind it saves the dictionary a jump: where several go on to the same word, the one whose
        # jump no other shares takes it
        opk = {k: (words[p][0] & ~NXT, words[p][1]) for k, p in rep.items()}
        into = {}
        for k in rep:
            if kind[k] == "GO" and k not in nxt:
                into.setdefault(su[k][0], []).append(k)
        soft = set()                                       # links that may be cut (at the price of a jump)
        for f, ks in into.items():
            if f in prev or f in rootc:
                continue
            for k in sorted(ks, key=lambda k: sum(opk[j] == opk[k] for j in ks)):
                if head(k) != f:
                    prev[f], nxt[k] = k, f
                    soft.add(k)
                    break

        def chain(k):
            r = [k]
            while r[-1] in nxt:
                r.append(nxt[r[-1]])
            return r
        at, free = {}, set(range(depth)) - set(fixed)

        def cut(ch, n):
            """the longest part of the run ch, at most n words, that ends whole or after a GO word"""
            while n and n < len(ch) and ch[n - 1] not in soft:
                n -= 1
            return min(n, len(ch))

        def put(a, ch):
            for j, x in enumerate(ch):
                at[a + j] = x
                free.discard(a + j)
        rest = []
        for r, k in sorted(fixed.items()):
            ch, n = chain(k), 1
            while n < len(ch) and r + n in free:
                n += 1
            m = cut(ch, n)
            if not m:
                raise ValueError(f"compact: root {r:#x} does not fit in front of the next one")
            put(r, ch[:m])
            rest += [ch[m:]] if m < len(ch) else []
        done = {x for ch in rest for x in ch} | set(at.values())
        rest += [chain(k) for k in node if k not in prev and k not in done]

        def runs():
            r = []
            for a in sorted(free):
                if r and sum(r[-1]) == a:
                    r[-1][1] += 1
                else:
                    r.append([a, 1])
            return sorted(r, key=lambda x: x[1])
        # the free runs, the smallest first, each filled by whole runs of words (a subset of them, as full as it gets)
        for a, n in runs():
            best = {0: ()}
            for i, ch in enumerate(sorted(rest, key=len)):
                for t, v in sorted(best.items(), reverse=True):
                    if t + len(ch) <= n and t + len(ch) not in best:
                        best[t + len(ch)] = (*v, i)
                if n in best:
                    break
            rs = sorted(rest, key=len)
            take = best[max(best)]
            for i in take:
                put(a, rs[i])
                a += len(rs[i])
            rest = [ch for i, ch in enumerate(rs) if i not in take]
        cuts = 0
        while rest:                                        # what is left is cut
            ch = rest.pop()
            for a, n in runs()[::-1]:
                m = cut(ch, n)
                if m:
                    put(a, ch[:m])
                    rest += [ch[m:]] if m < len(ch) else []
                    cuts += 1
                    break
            else:
                raise ValueError(f"compact: {sum(map(len, rest)) + len(ch)} words do not fit in {depth} ({len(live)} live, "
                                 f"{len(rep)} classes, {copies} copies; {len(free)} addresses free)")
        pos = {}
        for a in sorted(at):
            k = node[at[a]]
            if a in fixed or k not in pos or pos[k] not in fixed and at[pos[k]] != k:
                pos[k] = a                                  # the copy others jump to: the class's own word (a root's: the fixed one)
        E_ = E["NX"]

        def setn(a, nx, t):
            return a & ~NXT | (nx << _A["nx"][0]) | (t << _A["tgt"][0])
        new = [None] * depth
        for a, x in at.items():
            k = node[x]
            wa_, wb_ = words[rep[k]]
            if kind[k] == "GO":
                f = su[k][0]
                new[a] = (setn(wa_, E_["NEXT"], 0) if a + 1 in at and node[at[a + 1]] == f else setn(wa_, E_["JMP"], pos[f]), wb_)
            elif kind[k] == "RET":
                new[a] = (wa_, wb_)
            elif kind[k] == "DISP" or node[at[a + 1]] == su[k][1]:
                new[a] = (setn(wa_, E_[kind[k]], pos[su[k][0]]), wb_)
            else:                                          # the other side behind it
                new[a] = (setn(wa_, E_["JNC" if kind[k] == "JC" else "JC"], pos[su[k][1]]), wb_)
        if os.environ.get("GX_COMPACT_MUT"):                # (planted bugs, which same_flow must report)
            j = sorted(a for a in at if cls.flow(new[a][0])[0] in ("JC", "JNC"))[int(os.environ["GX_COMPACT_MUT"])]
            new[j] = (new[j][0] ^ (1 << _A["tgt"][0]), new[j][1])
        return new, {p: pos[c[p]] for p in live}, dict(live=len(live), classes=len(rep), copies=copies, cuts=cuts, used=len(at))

    @classmethod
    def same_flow(cls, words, roots, new, own=()):
        """proof that the new layout runs as the old one: from every root the two do the same word by word. A pair of
        addresses holds words equal in every field but nx and tgt and of the same kind, and their successors are pairs
        again; a CALL's two return addresses are a pair, so the hardware's two stacks hold pairs throughout and a RET
        goes on with one; a DISP goes on with the two programs' same root (or its own target). upc compares (own): the
        pairs at those addresses are the roots themselves"""
        NXT = (((1 << _A["nx"][1]) - 1) << _A["nx"][0]) | (((1 << _A["tgt"][1]) - 1) << _A["tgt"][0])
        seen, work = set(), [(o, n) for n, o in roots.items()]
        while work:
            pq = work.pop()
            if pq in seen:
                continue
            seen.add(pq)
            p, q = pq
            if new[q] is None:
                raise AssertionError(f"same_flow: {q:#x} (old {p:#x}) is unused")
            (a, b), (c, d) = words[p], new[q]
            ka, kc = cls.flow(a)[0], cls.flow(c)[0]
            turn = {ka, kc} == {"JC", "JNC"} and isa.ENUMS["C"][(a >> _A["cond"][0]) & ((1 << _A["cond"][1]) - 1)] in cls.PLAIN
            if a & ~NXT != c & ~NXT or b != d or ka != kc and not turn:
                raise AssertionError(f"same_flow: old {p:#x} and new {q:#x} differ")
            for r in own:
                if (p == roots[r]) != (q == r):
                    raise AssertionError(f"same_flow: {q:#x} (old {p:#x}) beside the hardware's own address {r:#x}")
            work += zip(cls.succs(a, p), cls.succs(c, q)[::-1 if turn else 1])
        return len(seen)

    @staticmethod
    def emit_dict(module, words, bs, aw, bw, tab, pcs, groups=None, raw=(), hmap=None, sb=isa.SLICE_B):
        """The same control store as an index ROM plus dictionaries ({module}d, docs/space-gxdict.md): the
        word's fields, A and B together, in field groups (groups: lists of ("A"|"B", field); default A and
        B), each group's distinct values in its own M10K ROM, read at the indices dx of the word at upc_n,
        which the engine selects as it selects upc_n: the index ROM (read at upc_n, like the old ROM) gives
        the next word's, the group holding A's tgt the jump target's, the return stack the return
        address's, h_dx the DISP handlers' and k_* the fixed entry points'. No clock is added: the
        dictionaries are read at the clock the old ROM was, so a_q/b_q/b_p/t_imm are the old ones.
        In each group the values at jump targets take the first indices, so a target's indices are
        sum(T_g) bits; the columns constant over the image are not stored (docs/geom-area-2.md).
        A group's item may be a part of a field, (slice, field, low bit, bits); raw: fields whose bits stand in the
        index ROM themselves, registered here instead of looked up; hmap: {handler: its address}, the only ones a DISP
        enters (h_dx is free for the others; else handler h is at h). sb: slice B's layout; tab None: no operand table."""
        depth = len(words)
        As = [a for a, _ in words]
        OA, OB = isa.offsets(isa.SLICE_A), isa.offsets(sb)
        if groups is None:
            groups = [[("A", n) for n, _ in isa.SLICE_A], [("B", n) for n, _ in sb]]
        groups = [[f if len(f) == 4 else (*f, 0, (OA if f[0] == "A" else OB)[f[1]][1]) for f in g] for g in [*groups, *([raw] if raw else [])]]
        RG = len(groups) - 1 if raw else None              # the raw bits' group (the last)
        assert sorted((s, f, lo + j) for g in groups for s, f, lo, n in g for j in range(n)) == \
            sorted([("A", n, j) for n in OA for j in range(OA[n][1])] + [("B", n, j) for n in OB for j in range(OB[n][1])])
        NX, TGT = OA["nx"], OA["tgt"]
        jumps = {E["NX"][k] for k in ("JMP", "JC", "JNC", "CALL", "DISP", "DJNZ")}

        def tgt(a):        # the PC an A word jumps to, or None
            nx, t = (a >> NX[0]) & ((1 << NX[1]) - 1), (a >> TGT[0]) & ((1 << TGT[1]) - 1)
            return t if nx in jumps else None
        tg = sorted({tgt(a) for a in As} - {None})
        WW = aw + bw
        Ws = [(bs[p] << aw) | As[p] for p in range(depth)]      # the whole word: {B, A}
        o, n = 0, (1 << WW) - 1
        for w in Ws:
            o |= w
            n &= w
        const = [not ((o >> k) & 1) or bool((n >> k) & 1) for k in range(WW)]

        def bits(s, f, l0, w):    # the whole word's bit positions of bits l0.. of field f of slice s
            lo = (OA if s == "A" else OB)[f][0] + l0
            return [lo + j + (0 if s == "A" else aw) for j in range(w)]
        gb = [[k for f in g for k in sorted(bits(*f)) if not const[k]] for g in groups]
        gt = [i for i, g in enumerate(groups) if any(f[:2] == ("A", "tgt") for f in g)][0]
        assert gt != RG and sum(f[:2] == ("A", "tgt") for g in groups for f in g) == 1

        def key(g, w):
            return sum(((w >> k) & 1) << j for j, k in enumerate(gb[g]))
        G = len(groups)
        tabs, idx, I, T = [], [], [], []
        for g in range(G):
            tk = sorted({key(g, Ws[t]) for t in tg})
            u = tk + sorted({key(g, w) for w in Ws} - set(tk))
            if g == RG:                                     # (the value is its own index)
                u = tk = list(range(1 << len(gb[g])))
            tabs.append(u)
            idx.append({v: i for i, v in enumerate(u)})
            I.append(max(1, (len(u) - 1).bit_length()))
            T.append((len(tk) - 1).bit_length())
        if os.environ.get("GX_DICT"):
            print("dictionaries:", [len(u) for u in tabs], "values, index bits", I, "at jump targets", [len({key(g, Ws[t]) for t in tg}) for g in range(G)])
        off = [sum(I[:g]) for g in range(G)]
        toff = [sum(T[:g]) for g in range(G)]
        DW, TW = sum(I), sum(T)

        def dxw(w):
            return sum(idx[g][key(g, w)] << off[g] for g in range(G))
        dx = [dxw(w) for w in Ws]

        def tdx(w):        # the target's indices, T_g bits a group (0 when the word does not jump)
            t = tgt(w & ((1 << aw) - 1))
            if t is None:
                return 0
            r = 0
            for g in range(G):
                i = idx[g][key(g, Ws[t])]
                assert i < (1 << T[g])
                r |= i << toff[g]
            return r
        tdk = {}
        for w in Ws:
            k = key(gt, w)
            assert tdk.setdefault(k, tdx(w)) == tdx(w), "a tgt group value with two targets"
        SW = [len(gb[g]) + (TW if g == gt else 0) for g in range(G)]
        store = [[v | ((tdk[v] << len(gb[g])) if g == gt else 0) for v in tabs[g]] for g in range(G)]
        src = {}           # whole-word bit k -> (group, stored bit)
        for g in range(G):
            for j, k in enumerate(gb[g]):
                src[k] = (g, j)

        def unstore(qs):   # the whole word and the target indices from the dictionaries' outputs
            w = n & ~sum(1 << k for k in src)
            for k, (g, j) in src.items():
                w |= ((qs[g] >> j) & 1) << k
            return w, qs[gt] >> len(gb[gt])
        # the round trip: every word, and every jump's target indices, from what is stored
        for p in range(depth):
            w, td = unstore([store[g][(dx[p] >> off[g]) & ((1 << I[g]) - 1)] for g in range(G)])
            assert w == Ws[p] and td == tdx(Ws[p])

        def cat(lo, hi):   # the whole word's bits hi..lo as a concatenation of stored and constant bits
            pieces, k = [], hi
            while k >= lo:
                if k in src:
                    g, j = src[k]
                    h, hj = k, j
                    while k - 1 >= lo and src.get(k - 1) == (g, j - 1):
                        k -= 1
                        j -= 1
                    pieces.append(f"q{g}[{hj}:{j}]" if hj != j else f"q{g}[{j}]")
                else:
                    h = k
                    while k - 1 >= lo and (k - 1) not in src:
                        k -= 1
                    c = (n >> k) & ((1 << (h - k + 1)) - 1)
                    pieces.append(f"{h - k + 1}'h{c:x}")
                k -= 1
            return "{" + ", ".join(pieces) + "}"
        tparts = []        # a_tdx: each group's T_g stored bits zero-extended to I_g, MSB first
        for g in reversed(range(G)):
            if I[g] > T[g]:
                tparts.append(f"{I[g] - T[g]}'d0")
            if T[g]:
                b0 = len(gb[gt]) + toff[g]
                tparts.append(f"q{gt}[{b0 + T[g] - 1}:{b0}]")
        ab = (depth - 1).bit_length()
        m = module + "d"
        dh = (DW + 3) // 4
        def fname(s, f, lo, n):
            return s + "." + f + ("" if n == (OA if s == "A" else OB)[f][1] else f"[{lo + n - 1}:{lo}]")
        gdesc = "; ".join((f"q{g}: {len(tabs[g])} x {SW[g]}" if g != RG else f"in the index ROM itself, q{g}: {SW[g]} bits") +
                          f" ({', '.join(fname(*f) for f in groups[g])})" for g in range(G))
        L = ["",
             f"// {m}: {module}'s words as an index ROM plus dictionaries (tools/gxasm asm.py emit_dict;",
             "// docs/space-gxdict.md, docs/geom-area-2.md): the engine gives dx, the indices of the word at upc_n,",
             "// selected as upc_n is: s_dx (the index ROM at s_addr = upc_n, which holds the indices of word s_addr + 1),",
             "// a_tdx (the indices of a_q's jump target, stored with the tgt group), the return stack's copy of s_dx,",
             "// h_dx (DISP handler h) or the k_* constants; in a hold (dre 0: the DISP stays) the dictionaries keep the",
             "// current word's (their read enable: the engine needs no copy of its indices). a_q, b_q, b_p and t_imm",
             f"// are {module}'s at every clock. The fields in {G} groups, each group's distinct values (those at the",
             f"// {len(tg)} jump targets first) in its own ROM: {gdesc}; {sum(const)} constant columns not stored.",
             f"module {m} #(parameter bit B2 = 1'b0) (",
             "    input  logic        clk,",
             f"    input  logic [{ab - 1}:0] s_addr,",
             f"    output logic [{DW - 1}:0] s_dx,",
             f"    input  logic [{DW - 1}:0] dx,",
             "    input  logic        dre,           // the dictionaries read at dx (0: they hold the current word)",
             f"    output logic [{aw - 1}:0] a_q,",
             f"    output logic [{DW - 1}:0] a_tdx,",
             f"    output logic [{bw - 1}:0] b_q,",
             f"    output logic [{bw - 1}:0] b_p,"]
        if tab is not None:
            L += [f"    input  logic [{isa.IMI_W - 1}:0] t_idx,",
                  f"    output logic [{isa.IMX_W - 1}:0] t_imm,"]
        L += ["    input  logic [5:0]  h,",
              f"    output logic [{DW - 1}:0] h_dx,"]
        L += [f"    output logic [{DW - 1}:0] k_{x.lower()}," for x in pcs]
        L[-1] = L[-1].rstrip(",")
        L += [");",
              f"    localparam int G = {G}, DW = {DW};   // index bits: " + ", ".join(f"q{g} {I[g]} at {off[g]}" for g in range(G)),
              f"    (* romstyle = \"M10K\", rom_style = \"block\" *) logic [{DW - 1}:0] rs [0:{depth - 1}];"]
        L += [f"    (* romstyle = \"M10K\", rom_style = \"block\" *) logic [{SW[g] - 1}:0] rd{g} [0:{(1 << I[g]) - 1}];"
              for g in range(G) if g != RG]
        L += [f"    logic [{SW[g] - 1}:0] q{g};" for g in range(G)]
        L += [f"    logic [{bw - 1}:0] b_q1;", "    initial begin"]
        for p in range(depth):
            L.append(f"        rs[{p}] = {DW}'h{dx[(p + 1) % depth]:0{dh}x};")
        for g in range(G):
            for i in range(1 << I[g]) if g != RG else ():
                L.append(f"        rd{g}[{i}] = {SW[g]}'h{(store[g][i] if i < len(store[g]) else 0):0{(SW[g] + 3) // 4}x};")
        L += ["    end",
              "    always_ff @(posedge clk) begin",
              f"        s_dx <= rs[s_addr[{ab - 1}:0]];"]
        L += [f"        if (dre) q{g} <= " + (f"rd{g}[dx[{off[g] + I[g] - 1}:{off[g]}]];" if g != RG else f"dx[{off[g] + I[g] - 1}:{off[g]}];")
              for g in range(G)]
        L += ["    end",
              f"    assign a_q = {cat(0, aw - 1)};",
              f"    assign b_q1 = {cat(aw, WW - 1)};",
              "    assign a_tdx = {" + ", ".join(tparts) + "};",
              "    generate if (B2) begin : g_b2",
              "        always_ff @(posedge clk) b_q <= b_q1;",
              "    end else begin : g_b1",
              "        assign b_q = b_q1;",
              "    end endgenerate",
              "    assign b_p = b_q1;",
              "    always_comb",
              "        case (h)"]
        for x in range(64) if hmap is None else sorted(hmap):
            L.append(f"            6'd{x}: h_dx = {DW}'h{dx[x if hmap is None else hmap[x]]:0{dh}x};")
        if hmap is not None:
            L.append(f"            default: h_dx = {{{DW}{{1'bx}}}};   // (never dispatched: gpu3d_gxeng checks)")
        L += ["        endcase"]
        L += [f"    assign k_{x.lower()} = {DW}'h{dx[pc]:0{dh}x};   // pc {pc:#x}" for x, pc in pcs.items()]
        # the operand table in logic (romstyle "logic": 32 functions of t_idx's 7 bits into t_imm's flops), not an
        # M10K: the same values, read at the same clock
        if tab is not None:
            L += ["    // the operand table: a ROM read at t_idx, in logic cells (was one M10K)",
                  f"    (* romstyle = \"logic\", rom_style = \"distributed\" *) logic [{isa.IMX_W - 1}:0] imt [0:{(1 << isa.IMI_W) - 1}];",
                  "    initial begin"]
            for i in range(1 << isa.IMI_W):
                L.append(f"        imt[{i}] = {isa.IMX_W}'h{(tab[i] if i < len(tab) else 0):08x};")
            L += ["`ifdef GXROM_IMT_MUT",
                  f"        imt[1] = imt[1] ^ {isa.IMX_W}'h2;   // (mutant: operand 1's bit 1)",
                  "`endif",
                  "    end",
                  "    always_ff @(posedge clk) t_imm <= imt[t_idx];"]
        L.append("endmodule")
        # the engine's dx width (gpu3d_gxeng DX_W) must be this image's
        eng = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../rtl/gpu3d/gpu3d_gxeng.sv")
        # (an image with its own width, DXW_<suffix> (D5: up3m), else DXW_DEF, the other images')
        et = open(eng).read()
        kw = "DXW_" + module.replace("gpu3d_gxrom_", "").upper()
        kw = kw if f"localparam int {kw} =" in et else "DXW_DEF"
        if f"localparam int {kw} = {DW};" not in et:
            raise ValueError(f"gpu3d_gxeng {kw} must be {DW} (the dictionaries' index bits)")
        return L

    def emit(self, path, depth=1024, module="gpu3d_gxrom", dict_pcs=None, dict_groups=None, index_shifts=False,
             roots=None, own=(), raw=(), hmap=None, dump=None):
        """roots: only the words the hardware can enter through these ({address: label or address}), in depth addresses, laid out
        again (compact, proved by same_flow); the labels move with them"""
        self.assemble()
        aw, bw = isa.width(isa.SLICE_A), isa.width(isa.SLICE_B)
        final, depth = depth, 2048 if roots else depth
        if max(self.at) >= depth:
            raise ValueError(f"control store overflow ({max(self.at) + 1} > {depth})")
        nop_a, nop_b = self.encode(Ins(_nop_fields(), "nop"))
        words = [self.encode(self.at[adr]) if adr in self.at else (nop_a, nop_b) for adr in range(depth)]
        n_at = len(self.at)
        if roots:
            roots = {r: self.resolve(v) for r, v in roots.items()}
            bad = [f"{v:#x}" for v in roots.values() if v not in self.at]
            if bad:
                raise ValueError("compact: no word at " + " ".join(bad))
            old = words
            words, moved, st = self.compact(old, roots, final, own)
            st["pairs"] = self.same_flow(old, roots, words, own)
            fill = words[min(roots)]                       # an unused address repeats a word (no new value in the dictionaries)
            words = [w if w is not None else fill for w in words]
            depth, n_at = final, st["used"]
            self.labels = {k: moved[v] for k, v in self.labels.items() if v in moved}
            self.compacted = st
        ab = (depth - 1).bit_length()
        # slice B keeps an index into the table of the image's distinct operands (the immediate with its
        # mode applied, isa.imx) and the divider fields as one code (isa.DV): isa.SLICE_B
        SB = isa.offsets(isa.SLICE_B)

        def fld(v, o, w):
            return (v >> o) & ((1 << w) - 1)

        def opd(b):
            return isa.imx(fld(b, *_B["imm"]), fld(b, *_B["im"]))
        tab = sorted({opd(b) for _, b in words})
        if index_shifts:
            shifts = {E["AOP"][name] for name in ("SHL", "SHR", "SAR")}
            counts = {opd(b) for _, b in words if fld(b, *_B["aop"]) in shifts
                      and fld(b, *_B["ys"]) == E["YS"]["IMM"]}
            if any(n >= 32 for n in counts):
                raise ValueError("GX literal shift counts must fit in five bits")
            # These literals are also used directly as B's index on the
            # shift path. Fill the other slots with ordinary IMT operands.
            remaining = iter(value for value in tab if value not in counts)
            slots = max(len(tab), max(counts, default=-1) + 1)
            tab = [idx if idx in counts else next(remaining, None) for idx in range(slots)]
        if len(tab) > 1 << isa.IMI_W:
            raise ValueError(f"{len(tab)} distinct immediates, more than the {1 << isa.IMI_W} a {isa.IMI_W}-bit index selects")
        tix = {v: i for i, v in enumerate(tab) if v is not None}
        tab = [v if v is not None else 0 for v in tab]
        dvx = {p: i for i, p in enumerate(isa.DV)}

        def pack(b):
            c = 0
            for n, (o, w) in SB.items():
                if n == "imi":
                    v = tix[opd(b)]
                elif n == "dv":
                    dq = (fld(b, *_B["div"]), fld(b, *_B["dqb"]) if fld(b, *_B["div"]) else 0)
                    if dq not in dvx:
                        raise ValueError(f"divider fields {dq} not in isa.DV")
                    v = dvx[dq]
                else:
                    v = fld(b, *_B[n])
                c |= v << o
            return c

        def view(b):       # what the engine uses of an assembled word: the fields, the operand, the divider pair
            return ({n: fld(b, *_B[n]) for n in SB if n in _B}, opd(b),
                    (fld(b, *_B["div"]), fld(b, *_B["dqb"]) if fld(b, *_B["div"]) else 0))

        def unpack(c):     # the engine's view of a stored word: the index looked up (t_imm), the code decoded
            return ({n: fld(c, *SB[n]) for n in SB if n in _B}, tab[fld(c, *SB["imi"])], isa.DV[fld(c, *SB["dv"])])
        # static proof: every stored word gives the engine what the assembled word gives it, field by field
        for adr, (_, b) in enumerate(words):
            c = pack(b)
            if c >> bw or unpack(c) != view(b):
                raise AssertionError(f"slice B packing: word {adr:#x} does not round-trip")
        self.imm_tab = tab
        lines = ["// Generated by tools/gxasm (ucode.py): geometry engine control store.",
                 "// B2: b_q a second clock later (an M10K output register) for a stage the user would register;",
                 "// b_p: the word b_q takes at the next clock (B2), for decodes registered beside b_q.",
                 f"// Slice B's immediate is an index (B_IMI) into this image's {len(tab)} distinct 32-bit operands",
                 "// (the immediate with its mode applied): t_imm = the operand of index t_idx, read at the clock",
                 "// (an M10K ROM; t_idx from b_p, so t_imm is b_q's operand), beside slice B's output register.",
                 f"// tools/gxasm checked all {depth} words: the stored word gives the engine the assembled word's view.",
                 f"module {module} #(parameter bit B2 = 1'b0) (",
                 "    input  logic        clk,",
                 "    input  logic [10:0] a_addr,",
                 f"    output logic [{aw - 1}:0] a_q,",
                 "    input  logic [10:0] b_addr,",
                 f"    output logic [{bw - 1}:0] b_q,",
                 f"    output logic [{bw - 1}:0] b_p,",
                 f"    input  logic [{isa.IMI_W - 1}:0] t_idx,",
                 f"    output logic [{isa.IMX_W - 1}:0] t_imm",
                 ");",
                 f"    logic [{aw - 1}:0] ra [0:{depth - 1}];",
                 f"    logic [{bw - 1}:0] rb [0:{depth - 1}];",
                 f"    logic [{bw - 1}:0] b_q1;",
                 "    initial begin"]
        for adr, (a, b) in enumerate(words):
            lines.append(f"        ra[{adr}] = {aw}'h{a:0{(aw + 3) // 4}x}; rb[{adr}] = {bw}'h{pack(b):0{(bw + 3) // 4}x};")
        lines += ["    end",
                  "    always_ff @(posedge clk) begin",
                  f"        a_q <= ra[a_addr[{ab - 1}:0]];",
                  f"        b_q1 <= rb[b_addr[{ab - 1}:0]];",
                  "    end",
                  "    generate if (B2) begin : g_b2",
                  "        always_ff @(posedge clk) b_q <= b_q1;",
                  "    end else begin : g_b1",
                  "        assign b_q = b_q1;",
                  "    end endgenerate",
                  "    assign b_p = b_q1;",
                  "    // the operand table: a ROM read at t_idx, one M10K (the engine takes t_imm with b_q)",
                  f"    (* romstyle = \"M10K\", rom_style = \"block\" *) logic [{isa.IMX_W - 1}:0] imt [0:{(1 << isa.IMI_W) - 1}];",
                  "    initial begin"]
        for i in range(1 << isa.IMI_W):
            lines.append(f"        imt[{i}] = {isa.IMX_W}'h{(tab[i] if i < len(tab) else 0):08x};")
        lines += ["    end",
                  "    always_ff @(posedge clk) t_imm <= imt[t_idx];",
                  "endmodule"]
        if dict_pcs:
            if dump:
                dump(words, [pack(b) for _, b in words], aw, bw)
            lines += self.emit_dict(module, words, [pack(b) for _, b in words], aw, bw, tab, dict_pcs, dict_groups, raw, hmap)
        open(path, "w").write("\n".join(lines) + "\n")
        return n_at, sum(1 for it in self.at.values() if it.where.endswith("(pad)"))


# ---------------------------------------------------------------- helpers
def _e(kind, name):
    return E[kind][name] if isinstance(name, str) else name


def jmp(t):            return {"nx": E["NX"]["JMP"], "tgt": t}
def call(t):           return {"nx": E["NX"]["CALL"], "tgt": t}
def ret():             return {"nx": E["NX"]["RET"]}
def disp(t):           return {"nx": E["NX"]["DISP"], "tgt": t}
def djnz(t):           return {"nx": E["NX"]["DJNZ"], "tgt": t}


def jc(c, t, bit=None):
    f = {"nx": E["NX"]["JC"], "tgt": t, "cond": _e("C", c)}
    if bit is not None:
        f["xarg"] = bit
    return f


def jnc(c, t, bit=None):
    f = {"nx": E["NX"]["JNC"], "tgt": t, "cond": _e("C", c)}
    if bit is not None:
        f["xarg"] = bit
    return f


def ra(addr, x=0):
    """port A reads addr + index register x (1..3)"""
    return {"ra": addr, "rax": x}


def rb(addr, x=0):
    return {"rb": addr, "rbx": x}


def w(addr, x=0):
    """write R to addr + index register x (stage M)"""
    return {"we": 1, "wa": addr, "wx": x}


_SH = {0: "S0", 9: "S9", 12: "S12", 21: "S21", 32: "S32", 31: "S31"}


def _imm(v):
    """an immediate: sign/zero-extended 24 bits, or 24 bits << 8"""
    v &= 0xFFFFFFFF
    s = v - (1 << 32) if v & 0x80000000 else v
    if -(1 << 23) <= s < (1 << 23):
        return {"imm": s & 0xFFFFFF, "im": E["IM"]["SX"]}
    if v < (1 << 24):
        return {"imm": v, "im": E["IM"]["ZX"]}
    if v & 0xFF == 0:
        return {"imm": v >> 8, "im": E["IM"]["SH8"]}
    raise ValueError(f"immediate {v:#x} not encodable")


# FF: the register-file words the attribute latches mirror, by latch index (set by ucode.py)
ATR_ADDR = []
# PU (FF with LUNIT): XS = ATR with this xsh reads the polygon unit's register named by the immediate
PU_XSH = 7
# labels a DISP may jump to besides the handler table (gpu3d_gxeng's dispatcher: FF's vertex entries)
DISP_ENTRY = []
# FF: the register-file words the vector MAC's lanes mirror (clip and texture matrix, RawTexCoords) and
# CurVertex (its latch, MB3) (set by ucode.py)
VM_ADDR = []
# M32 (gpu3d_gxeng): lane 0 has its own blocks, so a lane step leaves the accumulator alone, and VLDN (ADDM's code) loads the next row's products
VM_OWN = False
E["ACC"]["VLDN"] = E["ACC"]["ADDM"]
CURV_ADDR = []


def vxr(lane):
    """X operand: vector MAC lane lane's sum >> 12 (FF)"""
    return ("VXR", lane)


def vmac(kind, b):
    """vector MAC (FF): kind VLD (row 0), VLDT (row 4), VADD (the next row) or VLDN (M32: the next row, a load); each lane c adds
    row[c] * b, b: QB, an int (16-bit signed) or MB3 (CurVertex by row, then 0x1000)"""
    f = {"acc": _e("ACC", kind), "ma": E["MA"]["R"]}
    if isinstance(b, int):
        f["mb"] = E["MB"]["IMM"]
        f.update(_imm(b))
    else:
        f["mb"] = _e("MB", b)
    return f


def atr(addr):
    """X operand: the attribute latch of register-file word addr (FF)"""
    return ("ATR", ATR_ADDR.index(addr))


def op(aop, x="QA", y="ZERO", fl=False, sh=None):
    """ALU: R = x aop y. x: QA R ACCX P Q ZDOT MSEL, or atr(addr); y: QB R ZERO or an int"""
    if isinstance(x, tuple):
        f = {"aop": _e("AOP", aop), "xs": E["XS"][x[0]], "xsh": x[1]}
    else:
        f = {"aop": _e("AOP", aop), "xs": _e("XS", x)}
    if x == "ACCX":
        f["xsh"] = _e("XSH", _SH[sh or 0])
    if isinstance(y, int):
        f["ys"] = E["YS"]["IMM"]
        f.update(_imm(y))
    else:
        f["ys"] = _e("YS", y)
    if fl:
        f["fl"] = 1
    return f


def mac(acc, a="QA", b="QB"):
    """accumulate a * b: acc LD ADD SUB ADDM; a: QA R; b: QB R or an int"""
    f = {"acc": _e("ACC", acc), "ma": _e("MA", a)}
    if isinstance(b, int):
        f["mb"] = E["MB"]["IMM"]
        f.update(_imm(b))
    else:
        f["mb"] = _e("MB", b)
    return f


def divs(kind, qb):
    """start the divider: the accumulator (D64) or its low 32 bits (D32) over the ALU's Y operand"""
    return {"div": _e("DIV", kind), "dqb": isa.DQB[qb]}


def out(name):         return {"out": _e("O", name)}
def sm(name):          return {"out": E["O"]["KEY"], "xsh": SMOP[name]}   # USORT sort-table operation
def setx(k):           return {"xop": E["X"]["SETX"], "xarg": k}
def setxi(k, v):       return {"xop": E["X"]["SETXI"], "xarg": k, "ra": v}
def addx(k, d):        return {"xop": E["X"]["ADDX"], "xarg": k | ((d & 0x3F) << 2)}
def movx(k, j):        return {"xop": E["X"]["MOVX"], "xarg": k | (j << 2)}
def lci(n):            return {"xop": E["X"]["LCI"], "xarg": n}
def lcr():             return {"xop": E["X"]["LCR"]}
def dirty(v):          return {"xop": E["X"]["DIRTY"], "xarg": v}
def nh():              return {"nh": 1}
