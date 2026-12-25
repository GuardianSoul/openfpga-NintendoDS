"""AIG functions with BDD's interface, and equality of two of them by ABC (yosys-abc: cec)."""
import os, re, subprocess, tempfile
ABC = os.environ.get('NETOPT_ABC') or os.path.expanduser('~/Git/openfpga-PlayStation/build/tools/oss-cad-suite/bin/yosys-abc')
class AIG:
    """literals 2n and 2n + 1 (inverted) of node n; 0 and 1 are the constants"""
    def __init__(self, limit=2000000): self.n = [None]; self.u = {}; self.vars = {}; self.limit = limit
    def free(self): self.n = [None]; self.u.clear(); self.vars.clear()
    def var(self, v):
        r = self.vars.get(v)
        if r is None: r = 2 * len(self.n); self.n.append(None); self.vars[v] = r
        return r
    def NOT(self, f): return f ^ 1
    def AND(self, f, g):
        if f > g: f, g = g, f
        if f == 0 or f == g ^ 1: return 0
        if f == 1 or f == g: return g
        r = self.u.get((f, g))
        if r is None: r = 2 * len(self.n); self.n.append((f, g)); self.u[(f, g)] = r
        return r
    def OR(self, f, g): return self.AND(f ^ 1, g ^ 1) ^ 1
    def ite(self, f, g, h):
        if f == 1 or g == h: return g
        if f == 0: return h
        return self.OR(self.AND(f, g), self.AND(f ^ 1, h))
    def XOR(self, f, g): return self.ite(f, g ^ 1, g)
    def blif(self, f, path, inputs):
        """function f over the inputs (variable literals) as one network"""
        st = [f >> 1]; seen = set(); order = []
        while st:                                     # nodes below f, children first
            x = st[-1]
            if x in seen or self.n[x] is None: seen.add(x); st.pop(); continue
            ch = [y >> 1 for y in self.n[x] if y >> 1 not in seen]
            if ch: st.extend(ch); continue
            seen.add(x); order.append(x); st.pop()
        with open(path, 'w') as o:
            o.write('.model m\n.inputs %s\n.outputs f\n.names n0\n' % ' '.join('n%d' % (v >> 1) for v in inputs))
            for x in order:
                a, b = self.n[x]; o.write('.names n%d n%d n%d\n%d%d 1\n' % (a >> 1, b >> 1, x, a & 1 ^ 1, b & 1 ^ 1))
            o.write('.names n%d f\n%d 1\n.end\n' % (f >> 1, f & 1 ^ 1))
        return len(order)
    def support(self, f):
        st = [f >> 1]; seen = set(); s = []
        while st:
            x = st.pop()
            if x in seen: continue
            seen.add(x)
            if self.n[x] is None:
                if x: s.append(2 * x)
            else: st.extend(y >> 1 for y in self.n[x])
        return s
def cec(A, f, g, seconds=60):
    """True: ABC proves f and g the same function; False: it has an input where they differ; None: not decided"""
    if f == g: return True
    if f == g ^ 1: return False
    ins = sorted(set(A.support(f)) | set(A.support(g)))
    if not ins: return False
    with tempfile.TemporaryDirectory() as t:
        A.blif(f, t + '/a.blif', ins); A.blif(g, t + '/b.blif', ins)
        try: r = subprocess.run([ABC, '-c', 'cec -T %d -C 5000000 %s/a.blif %s/b.blif' % (seconds, t, t)], cwd=t, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=seconds * 3 + 30).stdout.decode()
        except (OSError, subprocess.TimeoutExpired): return None
    if re.search(r'Networks are equivalent', r): return True
    if re.search(r'NOT EQUIVALENT', r): return False
    return None
if __name__ == '__main__':
    # self test: 24-bit adders two ways, a planted bug
    A = AIG(); a = [A.var(('a', i)) for i in range(24)]; b = [A.var(('b', i)) for i in range(24)]
    def add(x, y, c, bug=-1):
        s = []
        for i, (p, q) in enumerate(zip(x, y)):
            s.append(A.XOR(A.XOR(p, q), c)); c = A.OR(A.AND(p, q), A.AND(c, A.OR(p, q) if i != bug else A.XOR(p, q ^ 1)))
        return s + [c]
    s1 = add(a, b, 0); s2 = add(b, a, 0)
    d1 = add([x ^ 1 for x in a], b, 1); d1 = [x ^ 1 for x in d1]          # ~(~a + b + 1) = a - b - 1
    d2 = add(a, [x ^ 1 for x in b], 0)                                     # a + ~b      = a - b - 1
    s3 = add(a, b, 0, 11)
    print('a+b = b+a', [cec(A, x, y) for x, y in zip(s1, s2)][-3:], ' a-b two ways', cec(A, d1[23], d2[23]), ' planted bug', cec(A, s1[23], s3[23]))
