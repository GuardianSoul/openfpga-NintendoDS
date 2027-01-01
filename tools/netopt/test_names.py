#!/usr/bin/env python3
"""test_names.py NETLIST.pkl NETLIST.vqm OUT.vqm: nl.py's emit() on nets and cells of the top level. A new cell there takes two bits of the counter
`count` (declared as escaped names), and a cell of the pad controller that read them is written anew: vqm.py and wholeeq.py on OUT must find the same
functions. With emit() as it was until 2026-12-29 wholeeq.py finds 12 different ones, as in fit #4633."""
import sys, os, copy
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from nl import NL, emit, LC
N = NL(sys.argv[1]); P='io_pad_controller:ipm|'
# WideAnd0~2 = and of count[4,10,15,8]: a new cell at the top level takes two of them, the old one is written anew
n=[k for k,c in N.cells.items() if c['type']==LC and c['ports'].get('combout')==[P+'WideAnd0~2']][0]; c=copy.deepcopy(N.cells[n]); par=lambda m:{'shared_arith':'off','extended_lut':'off','lut_mask':m}
N.cells['netopt_wt_I']={'type':LC,'ports':{'dataa':['count[4]'],'datab':['count[10]'],'combout':['netopt_wt']},'params':par('8'*16)}
N.cells[n]={'type':LC,'ports':{'dataa':['netopt_wt'],'datab':['count[15]'],'datac':['count[8]'],'combout':[P+'WideAnd0~2']},'params':par('80'*8)}
print(emit(N, *sys.argv[1:4]))
