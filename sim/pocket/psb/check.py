#!/usr/bin/env python3
"""Check a tb_psb run (sim/pocket/psb/run.sh): the dumped log (tools/ds/psb_log.py) and the tb's END line.

    check.py SCENARIO LOG.hex RUN.log [W_MAIN] [PASSES] [OLD_RECORDS]

Scenarios (each prints PASS or FAIL with the reasons):
  normal  every record of steps 1-8 and 10 ok with 0 errors, 9 and 11 (wrong burst-write latency) with errors; steps
          3-7 at least W_MAIN words; LC6 8-word reads slower than LC4's (the profile load took); no model error
          outside the scan steps; one launch, PASSES x 11 records
  stuck   one record timed out (status timeout, a sequencer and a chip timeout counted), the run went on: the next
          step's record follows, every other record as in normal
  flip    one record with errors: exactly 1 error, in lane 0, positions and banks sum 1, the read word = the expected
          with bit 5 flipped, the bit masks bit 5 only
  resume  the old log said step 5 was running without progress: its record (status hung) first, then step 6; step 5
          skipped (hung before) in the next pass; launches 4; the hung mask bit 4; the old records kept
  warm    the old log ended normally: launches 4, the new launch's records after the old ones, from step 1
  stop    START: the last record stopped, the header's state stopped, the DS-like traffic after it checked and clean
  wadj    the chips' write latency one less than the probe's WL (chips at LC, WL = LC + 1): steps 3-8, 10 and 11 with
          errors, step 9 (WL - 1 = LC) clean, steps 1-2 clean
"""
import re
import struct
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / 'tools/ds'))
import psb_log  # noqa: E402

scen, logf, runf = sys.argv[1:4]
w_main = int(sys.argv[4]) if len(sys.argv) > 4 else 4096
passes = int(sys.argv[5]) if len(sys.argv) > 5 else 2
old_recs = int(sys.argv[6]) if len(sys.argv) > 6 else 7
words = [int(x, 16) for x in Path(logf).read_text().split()]
h = psb_log.parse(struct.pack('<%dI' % len(words), *words))
run = Path(runf).read_text()
m = re.search(r'^END (.*)$', run, re.M)
end = dict(zip(m.group(1).split()[::2], map(int, m.group(1).split()[1::2]))) if m else None
recs = [r for r in h.get('record_list', []) if not r.get('bad')]
bad = []


def need(cond, why):
    if not cond:
        bad.append(why)


need(end is not None, 'the tb did not end normally: ' + ' | '.join(l for l in run.splitlines() if 'FAIL' in l)[:300])
need(h.get('valid'), 'header invalid: %s' % h.get('why'))
if end and scen not in ('wadj',):
    need(end['model_errors'] == 0, '%d chip-model errors outside the scan steps' % end['model_errors'])
new = [r for r in recs if r['launch'] == h.get('launch')] if scen in ('resume', 'warm') else recs


def clean(r):
    return r['status'] == 0 and r['errors'] == 0


def as_normal(rs, skip=()):
    for r in rs:
        if r['index'] in skip:
            continue
        if r['step'] in (9, 11):
            need(r['status'] == 1 and r['errors'] > 0, 'record %d: the scan at latency %d found no error' % (r['index'], r['wlat']))
        elif r['status'] in (3, 4):
            continue
        else:
            need(clean(r), 'record %d step %d: status %d, %d errors (first %s)' % (r['index'], r['step'], r['status'], r['errors'], r['first']))
            if r['step'] in (3, 4, 5, 6, 7) and r['status'] == 0:
                need(r['written'] >= w_main, 'record %d step %d: %d words written < %d' % (r['index'], r['step'], r['written'], w_main))


if end and scen != 'stuck':
    need(end['ce_low_max'] <= 40, 'CE# low %d clk_mem at most in a burst' % end['ce_low_max'])
if scen == 'normal':
    need(h['launches'] == 1 and h['launch'] == 1, 'launches %d launch %d' % (h['launches'], h['launch']))
    need(len(recs) == passes * 11, '%d records, expected %d' % (len(recs), passes * 11))
    need([r['step'] for r in recs] == list(range(1, 12)) * passes, 'step order %s' % [r['step'] for r in recs])
    as_normal(recs)
    s1 = [r for r in recs if r['step'] == 1]
    s2 = [r for r in recs if r['step'] == 2]
    need(s1 and s2 and s2[0]['r8_clk'] > s1[0]['r8_clk'],
         'LC6 8-word reads (%s clk_mem) not slower than LC4 (%s)' % (s2[0]['r8_clk'] if s2 else '-', s1[0]['r8_clk'] if s1 else '-'))
    for r in recs:
        if r['step'] == 3:
            need(r['w4_clk'] > 0 and r['r8_clk'] > 0 and r['r4_clk'] > 0, 'step 3 measured no 4-word writes or reads')
        if r['step'] == 4:
            need(r['w8_clk'] > 0, 'step 4 measured no 8-word writes')
        if r['step'] == 1:
            need(r['w1_clk'] > 0 and r['w8_clk'] > 0, 'step 1 measured no async writes')
        if r['step'] == 7:
            need(r['cpu_checked'] > 0, 'step 7 checked no CPU-stream words')
        need(r['cfg_loads'] == (0 if r['status'] in (3, 4, 6) else 1), 'record %d: %d profile loads' % (r['index'], r['cfg_loads']))
elif scen == 'stuck':
    to = [r for r in recs if r['status'] == 2]
    need(len(to) == 1, '%d timed-out records, expected 1' % len(to))
    if to:
        t = to[0]
        need(t['seq_timeouts'] >= 1 and t['chip_timeouts'] >= 1, 'the timeout record counts seq %d chip %d' % (t['seq_timeouts'], t['chip_timeouts']))
        need(end and end['ce_low_max'] <= 80, 'a chip held CE# low %s clk_mem (the chip timeout lets go after ~60)' % (end and end['ce_low_max']))
        nxt = [r for r in recs if r['index'] == t['index'] + 1]
        need(nxt and nxt[0]['step'] == (t['step'] % 11) + 1, 'no record for the step after the timeout')
        as_normal(recs, skip=(t['index'],))
elif scen == 'flip':
    e = [r for r in recs if r['errors'] and r['step'] not in (9, 11)]
    need(len(e) == 1, '%d records with errors, expected 1' % len(e))
    if e:
        r = e[0]
        f = r['first']
        need(r['errors'] == 1 and r['status'] == 1, 'errors %d status %d' % (r['errors'], r['status']))
        need(r['lanes'] == [1, 0, 0, 0], 'lanes %s' % r['lanes'])
        need(sum(r['positions']) == 1 and sum(r['banks']) == 1, 'positions %s banks %s' % (r['positions'], r['banks']))
        need(f and f['read'] ^ f['expected'] == 1 << 5, 'first error %s' % f)
        need((r['bits_0to1'] | r['bits_1to0']) == 1 << 5 and not (r['bits_0to1'] & r['bits_1to0']),
             'bit masks %08x %08x' % (r['bits_0to1'], r['bits_1to0']))
        as_normal(recs, skip=(r['index'],))
elif scen == 'resume':
    need(h['launches'] == 4, 'launches %d' % h['launches'])
    need(h['resumed'] == 5 and h['hung_mask'] & (1 << 4), 'resumed %d hung mask %x' % (h['resumed'], h['hung_mask']))
    need(len(recs) >= old_recs and all(r['launch'] == 3 for r in recs[:old_recs]), 'the old records were not kept')
    need(new and new[0]['step'] == 5 and new[0]['status'] == 6, 'the first new record %s' % (new[0] if new else None))
    need(len(new) > 1 and new[1]['step'] == 6, 'the run did not resume with step 6')
    s5 = [r for r in new[1:] if r['step'] == 5]
    need(s5 and all(r['status'] == 3 for r in s5), 'step 5 not skipped later: %s' % [r['status'] for r in s5])
    as_normal(new[1:])
elif scen == 'warm':
    need(h['launches'] == 4 and not h['resumed'], 'launches %d resumed %d' % (h['launches'], h['resumed']))
    need(len(recs) >= old_recs and all(r['launch'] == 3 for r in recs[:old_recs]), 'the old records were not kept')
    need(new and new[0]['index'] == old_recs and new[0]['step'] == 1, 'the new launch did not start at step 1 after the old records')
    as_normal(new)
elif scen == 'stop':
    need(recs and recs[-1]['status'] == 5, 'the last record %s' % (recs[-1] if recs else None))
    need(h['state'] == 2, 'header state %d' % h['state'])
    need(end and end['own'] == 0 and end['ds_checked'] > 100 and end['ds_bad'] == 0,
         'the DS path after the stop: %s' % end)
    as_normal(recs[:-1])
elif scen == 'wadj':
    for r in recs:
        if r['step'] in (1, 2, 9):
            need(clean(r), 'record %d step %d (should be clean): status %d errors %d' % (r['index'], r['step'], r['status'], r['errors']))
        else:
            need(r['errors'] > 0 and r['status'] == 1, 'record %d step %d: no errors with the wrong write latency' % (r['index'], r['step']))
else:
    sys.exit('unknown scenario ' + scen)
print('%s %s: %d records%s' % ('PASS' if not bad else 'FAIL', scen, len(recs), '' if not bad else '\n  ' + '\n  '.join(bad[:12])))
sys.exit(1 if bad else 0)
