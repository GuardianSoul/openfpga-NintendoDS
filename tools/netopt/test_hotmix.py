#!/usr/bin/env python3
"""test_hotmix.py: hotmix.py on short lists and the logs of two fits. With MISSED, and only then, the one bit that missed gets the limit its fit showed; a
bus that was late only in the fit of another netlist does not; a late block of a generate loop (lane[2] in the list, lane_2 in the timing report) counts
as late; an end on time keeps its limit. And hotlost.py: a memory under a new hash is a line to rename, one with another name is not. One second."""
import os, subprocess, sys, tempfile
T = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, T)
from hotlost import lost
ram = 'top|lane[2].one.u_ram|auto|ram_block1a*~portaaddr'
OLD = ['clock 3.42 0 clk', ' 0.46 16.40 2 top|keep[1]', ' -0.13 16.11 1 top|keep[0]', ' 1.00 12.00 1 top|x', ' 1.52 11.05 8 ' + ram, ' 0.69 16.76 20 top|z']
NEW = ['clock 3.42 0 clk', ' 0.52 17.09 17 top|keep', ' 0.20 11.20 1 top|x', ' 0.59 9.83 8 ' + ram, 'free 9.00 top|y']
WORST = [' -0.08 15.04 1 top|keep[0]', ' 0.96 10.21 8 ' + ram, ' 0.10 11.10 1 top|x', ' 2.07 10.32 3 top|z']
LOG = [(-0.077, 'top|a', 'top|keep[0]~DUPLICATE'), (-0.355, 'top|b[17]', 'top|lane_2.one.u_ram|auto|ram_block1a6~porta_address_reg5'), (0.9, 'top|c', 'top|x'), (2.052, 'top|d', 'top|z')]
ELSE = [(-1.085, 'top|e', 'top|z')]                 # the fit of another netlist
bad = 0
def check(what, got, want):
    global bad
    bad += got != want; print('%-4s %-58s %s' % ('ok' if got == want else 'BAD', what, got if got == want else '%s, not %s' % (got, want)))
with tempfile.TemporaryDirectory() as d:
    p = lambda n: os.path.join(d, n)
    for n, x in (('old', OLD), ('new', NEW), ('worst', WORST)): open(p(n), 'w').write('\n'.join(x) + '\n')
    for n, x in (('log', LOG), ('log2', ELSE)): open(p(n), 'w').write(''.join('; %.3f ; %s ; %s ; clk ; clk ; 14.917 ;\n' % y for y in x))
    for missed in (0, 1):
        e = dict(os.environ, MISSED=p('worst') + ' ' + p('log')) if missed else {k: v for k, v in os.environ.items() if k != 'MISSED'}
        r = subprocess.run([sys.executable, '-B', T + '/hotmix.py', p('old'), p('new'), '-', p('log'), p('log2')], capture_output=True, text=True, env=e); assert not r.returncode, r.stderr
        L = {l.split(None, 3)[3]: float(l.split()[1]) for l in r.stdout.splitlines() if l.split()[0] not in ('clock', 'start', 'free')}; how = 'with MISSED' if missed else 'without'
        check(how + ': the bit that missed', L['top|keep[0]'], 15.04 if missed else 16.11)
        check(how + ': the bit beside it', L['top|keep[1]'], 16.40)
        check(how + ': the late block of a generate loop', L[ram], 9.83)
        check(how + ': an end on time', L['top|x'], 12.00)
        check(how + ': late in the fit of another netlist', L['top|z'], 16.76)
        check(how + ': the line of an end no fit listed', 'free 9.00 top|y' in r.stdout, True)
A, B = 'top|altsyncram:%s|altsyncram_%s:auto_generated|ram_block1a*~portawe', 'top|r[3]'
check('hotlost: a new hash, a new name, one that is there', lost([A % ('a', '3eo1'), A % ('lw', '3eo1'), B], {A % ('a', 'a152'), A % ('u_lw', 'a152'), B}), ([(A % ('a', '3eo1'), A % ('a', 'a152'))], [A % ('lw', '3eo1')]))
check('hotlost: the new hash has its line already', lost([A % ('a', '3eo1'), A % ('a', 'a152')], {A % ('a', 'a152')}), ([], []))
print('RESULT', 'FAIL' if bad else 'PASS'); sys.exit(bad > 0)
