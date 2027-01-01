#!/usr/bin/env python3
"""test_hotlate.py: hotlate.py on a made-up fit of four late ends: a wire that goes round (its end is left out, whatever the bits' names), a long wire over a
long way (#4654: 3.03 ns over 17 columns; counts), an end with two late paths of which one has no detour (counts), one late at 0 C only (gets that slack).
And it must stop when a report that the receipt names is missing, empty or short. One second."""
import os, subprocess, sys, tempfile
T = os.path.dirname(os.path.abspath(__file__)); bad = 0
def path(s, a, b, wires):
    """a report's path: wires are (ns, columns); each ends in a cell of 0.1 ns"""
    x, t = 10, 0.5; o = ['Path #1: Setup slack is %.3f (VIOLATED)' % s, '; From Node ; %s ;' % a, '; To Node ; %s ;' % b, '; Data Arrival Path ;', '; 0.5 ; 0.5 ; ; uTco ; 1 ; FF_X10_Y5_N0 ; %s ;' % a]
    for ns, d in wires:
        x += d if x < 40 else -d; t += ns
        o += ['; %.2f ; %.2f ; RR ; IC ; 1 ; LABCELL_X%d_Y5_N0 ; c|dataa ;' % (t, ns, x), '; %.2f ; 0.1 ; RR ; CELL ; 1 ; LABCELL_X%d_Y5_N0 ; c|combout ;' % (t + .1, x)]
    return '\n'.join(o + ['; Data Required Path ;', '']) + '\n'
ROUND = path(-.4, 'top|a', 'top|round[3]', [(.6, 2), (4.4, 8)]); FAR = path(-.025, 'top|a', 'top|far[28]', [(1.6, 12), (3.03, 17)])
BOTH = path(-.3, 'top|a', 'top|both', [(3.5, 3)]) + path(-.1, 'top|b', 'top|both', [(.6, 2)]); COLD = path(-.31, 'top|a', 'top|cold', [(.6, 2)])
LOG = [(-.4, 'round[3]'), (-.025, 'far[28]'), (-.3, 'both'), (.005, 'cold'), (.7, 'fine')]
RECEIPT = """ENDPOINT SETUP 8_slow_1100mv_0c clk slack -0.310 req 14.917 from top|a to top|cold
DETAIL SETUP 8_slow_1100mv_85c clk output_files/negative_SETUP_8_slow_1100mv_85c_11.rpt endpoints 3 limit 200
DETAIL SETUP 8_slow_1100mv_0c clk output_files/negative_SETUP_8_slow_1100mv_0c_11.rpt endpoints 1 limit 200
"""
def check(what, got, want):
    global bad
    bad += got != want; print('%-4s %-52s %s' % ('ok' if got == want else 'BAD', what, got if got == want else '%s, not %s' % (got, want)))
with tempfile.TemporaryDirectory() as d:
    p = lambda n: os.path.join(d, n)
    def run(hot, cold):
        """{end: slack} of what it leaves in the log, or how it ended"""
        F = []
        for n, x in (('85c', hot), ('0c', cold)):
            if x is not None: F.append(p('1.negative_SETUP_8_slow_1100mv_%s_11.rpt' % n)); open(F[-1], 'w').write(x)
        open(p('log'), 'w').write(''.join('; %.3f ; top|a ; top|%s ; clk ; clk ; 14.917 ;\n' % x for x in LOG)); open(p('receipt'), 'w').write(RECEIPT)
        r = subprocess.run([sys.executable, '-B', T + '/hotlate.py', p('log'), p('receipt'), p('out')] + F, capture_output=True, text=True)
        if r.returncode: return 'stopped' if 'late ends by the receipt' in r.stderr else r.stderr[-300:]
        return {l.split(';')[3].strip()[4:]: float(l.split(';')[1]) for l in open(p('out'))}
    out = run(ROUND + FAR + BOTH, COLD); check('all reports there', isinstance(out, dict), True); out = out if isinstance(out, dict) else {}
    check('late by a detour: left out', out.get('round[3]'), None); check('a long wire over a long way: counts', out.get('far[28]'), -.025)
    check('one of its late paths without a detour: counts', out.get('both'), -.3); check('late at 0 C only: that slack', out.get('cold'), -.31)
    check('on time: as it was', out.get('fine'), .7)
    check('a report missing', run(None, COLD), 'stopped'); check('a report empty', run('', COLD), 'stopped'); check('a report cut short', run(ROUND + FAR, COLD), 'stopped')
print('RESULT', 'FAIL' if bad else 'PASS'); sys.exit(bad > 0)
