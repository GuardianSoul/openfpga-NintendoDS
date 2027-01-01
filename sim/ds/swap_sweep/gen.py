#!/usr/bin/env python3
"""gen.py OUT: nds_top's nds_gpu3d instance with the card's parameters (core_top_ds's values over nds_top's defaults), for tb.sv."""
import os, re, sys
def pars(f):
    t = re.sub(r"//.*", "", open(f).read())
    return {m[1]: m[2].strip() for m in re.finditer(r"parameter\s+(?:integer|int|bit)?\s*(?:unsigned)?\s*(\w+)\s*=\s*([^,\n)]+)", t)}
top, own = pars("rtl/ds/nds_top.sv"), pars("rtl/pocket/core_top_ds.sv")
ct = re.sub(r"//.*", "", open("rtl/pocket/core_top_ds.sv").read()); k = ct.index("nds_top #(")
def ev(e):                                                          # an expression of core_top_ds's parameters
    e = re.sub(r"[A-Za-z_]\w*", lambda m: "(" + str(ev(own[m[0]])) + ")" if m[0] in own else m[0], e)
    return e
core = {m[1]: ev(m[2]) for m in re.finditer(r"\.(\w+)\(((?:[^()]|\([^()]*\))*)\)", ct[k:ct.index(") u_nds", k) if ") u_nds" in ct[k:] else k + 60000])}
src = re.sub(r"//.*", "", open("rtl/ds/nds_top.sv").read())
i = src.index("nds_gpu3d #("); j = src.index(") u_gpu3d (", i)
body = src[i + len("nds_gpu3d #("):j]
core.update(e.split("=") for e in os.environ.get("SET", "").split())      # SET="GX_CM3=1 ...": other values than the card's
need, val = [], {}
def res(n):
    if n in val or n not in top: return
    v = core.get(n, top[n]); val[n] = v
    if v == n: val[n] = v = top[n]
    for w in re.findall(r"[A-Za-z_]\w*", v): res(w)
    need.append(n)
for e in re.findall(r"\.\w+\((.*?)\)(?=,|\s*$)", body, re.S):
    for w in re.findall(r"[A-Za-z_]\w*", e): res(w)
out = [f"localparam integer {n} = {'PSW' if n == 'GX_PSW' else val[n]};" for n in need]
out.append("nds_gpu3d #(" + body + ") u (.*, .l3d_next());")
open(sys.argv[1], "w").write("\n".join(out) + "\n")
