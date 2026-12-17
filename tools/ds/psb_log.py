#!/usr/bin/env python3
"""Read the PSRAM sync-burst probe's log (rtl/pocket/nds_psb.sv; docs/results/psram-sbprobe-20261201).

    tools/ds/psb_log.py LOG.ndg [--json] [--records]

LOG.ndg is the Pocket's diagnostics slot file (Saves/nds/common/<game>.ndg, 512 KiB, little-endian 32-bit words) or the
simulation's dump of the same words. Prints the header (launches, the step running when the log was written, the
steps found hung), each launch's steps summed over its passes, the burst-write latency scan, and the verdict against
plan-next §26.1's bar (0 errors over >= 10^9 words written in each of steps 3-7 in a launch, step 2 clean, step 8 clean).
--records prints every record; --json prints the parsed log for scripts (sim/pocket/psb/check.py).
The clk_mem columns are the most nds_psram took for one request of that kind in the step (its sequencer from the IDLE
edge that took it to RSP; a request's whole time is 2 more): w4/w8 the 4-/8-word writes (sync bursts in steps 3-7 and
9-11, async in 1 and 8), r4/r8 the reads, w1 the async word writes. A step's mean clk_sys per word written is its
clk_sys / written words (--records).
"""
import json
import struct
import sys

MAGIC = 0x31425350
STEPS = {1: 'async control', 2: 'LC6 reads', 3: '4-word bursts', 4: '8-word bursts', 5: 'patterns',
         6: 'turnarounds', 7: 'with CPU reads', 8: 'async + retention', 9: 'scan WL-1', 10: 'scan WL', 11: 'scan WL+1'}
STATUS = {0: 'ok', 1: 'ERRORS', 2: 'TIMEOUT', 3: 'skipped (hung before)', 4: 'skipped (step it needs failed)',
          5: 'stopped (START)', 6: 'HUNG (last launch)', 7: 'WATCHDOG'}
OPS = {0: 'cfg', 1: 'word write', 2: '4-word write', 3: '8-word write', 4: '4-word read', 5: '8-word read'}
BAR = 10 ** 9


def parse(data):
    n = len(data) // 4
    w = struct.unpack('<%dI' % n, data[:n * 4])
    if n < 16 or w[0] != MAGIC:
        return {'valid': False, 'why': 'no PSB1 header (magic %08x)' % (w[0] if n else 0)}
    hdr = w[:16]
    x = 0
    for v in hdr[:15]:
        x ^= v
    ok_sum = x == hdr[15]
    h = {'valid': ok_sum, 'why': '' if ok_sum else 'header checksum', 'version': hdr[1] >> 24,
         'lc': (hdr[1] >> 16) & 0xFF, 'm_bits': hdr[1] & 0xFF,
         'wl': ((hdr[1] >> 8) & 0xFF) if hdr[1] >> 24 >= 2 else (hdr[1] >> 16) & 0xFF,   # (version 1: WL = LC)
         'launches': hdr[2] & 0xFFFF,
         'state': hdr[3] >> 28, 'step': (hdr[3] >> 24) & 15, 'pass': (hdr[3] >> 16) & 0xFF, 'launch': hdr[3] & 15,
         'seconds': hdr[4], 'last_progress': hdr[5], 'step_words': hdr[6], 'step_errors': hdr[7],
         'records': hdr[8] & 0x3FFF, 'hung_mask': hdr[9] & 0x7FF, 'resumed': (hdr[9] >> 16) & 15,
         'passes': hdr[10] & 0xFF}
    recs = []
    i = 0
    while True:
        b = 64 + 16 * i
        if b + 16 > n:
            break
        r = w[b:b + 16]
        # the header (written once a second and after each record) may miss the last record or two: take records past
        # its count while they are this launch's
        if i >= h['records'] and (r[0] >> 24 != 0xA5 or (r[0] & 15) != h['launch'] or i > h['records'] + 2):
            break
        i += 1
        if r[0] >> 24 != 0xA5:
            recs.append({'index': i - 1, 'bad': True})
            continue
        fa = r[7]
        recs.append({
            'index': i - 1, 'step': (r[0] >> 20) & 15, 'status': (r[0] >> 16) & 15, 'pass': (r[0] >> 8) & 0xFF,
            'wlat': (r[0] >> 4) & 15, 'launch': r[0] & 15,
            'written': r[1], 'checked': r[2], 'errors': r[3],
            'lanes': [(r[4] >> (8 * k)) & 0xFF for k in range(4)],
            'banks': [(r[5] >> (8 * k)) & 0xFF for k in range(4)],
            'positions': [(r[6] >> (4 * k)) & 15 for k in range(8)],
            'first': {'op': OPS.get(fa >> 29, '?'), 'cpu': (fa >> 28) & 1, 'addr': fa & 0x1FFFFF,
                      'expected': r[8], 'read': r[9]} if r[3] else None,
            'bits_0to1': r[10], 'bits_1to0': r[11],
            'w4_clk': r[12] >> 24, 'w8_clk': (r[12] >> 16) & 0xFF, 'r4_clk': (r[12] >> 8) & 0xFF, 'r8_clk': r[12] & 0xFF,
            'w1_clk': r[13] >> 24, 'cfg_clk': (r[13] >> 16) & 0xFF,
            'seq_timeouts': (r[13] >> 12) & 15, 'chip_timeouts': (r[13] >> 8) & 15, 'watchdogs': (r[13] >> 4) & 15,
            'cfg_loads': r[13] & 15, 'clk_sys': r[14] * 256, 'cpu_checked': r[15]})
    h['record_list'] = recs
    return h


def summarize(h):
    """Per launch and step: passes, words, errors, worst status; the bar's verdict per launch."""
    out = {}
    for r in h['record_list']:
        if r.get('bad'):
            continue
        L = out.setdefault(r['launch'], {})
        s = L.setdefault(r['step'], {'records': 0, 'written': 0, 'checked': 0, 'errors': 0, 'statuses': {},
                                    'w4': None, 'w8': None, 'r4': None, 'r8': None, 'w1': None, 'clk_sys': 0})
        s['records'] += 1
        for k in ('written', 'checked', 'errors', 'clk_sys'):
            s[k] += r[k]
        st = STATUS.get(r['status'], str(r['status']))
        s['statuses'][st] = s['statuses'].get(st, 0) + 1
        for k, f in (('w4', 'w4_clk'), ('w8', 'w8_clk'), ('r4', 'r4_clk'), ('r8', 'r8_clk'), ('w1', 'w1_clk')):
            if r[f]:
                s[k] = r[f] if s[k] is None else max(s[k], r[f])
    verdict = {}
    for L, steps in out.items():
        bad = []
        for st in (3, 4, 5, 6, 7):
            s = steps.get(st)
            if not s or s['errors'] or set(s['statuses']) - {'ok'} or s['written'] < BAR:
                bad.append(st)
        for st in (1, 2, 8):
            s = steps.get(st)
            if not s or s['errors'] or set(s['statuses']) - {'ok'}:
                bad.append(st)
        verdict[L] = {'pass': not bad, 'failing_steps': sorted(bad)}
    return out, verdict


def main():
    args = [a for a in sys.argv[1:] if not a.startswith('--')]
    if not args:
        sys.exit(__doc__)
    h = parse(open(args[0], 'rb').read())
    if not h.get('record_list') and not h['valid']:
        sys.exit('not a probe log: ' + h['why'])
    per, verdict = summarize(h)
    if '--json' in sys.argv:
        h['summary'] = {str(L): {str(k): v for k, v in st.items()} for L, st in per.items()}
        h['verdict'] = {str(k): v for k, v in verdict.items()}
        print(json.dumps(h, indent=1))
        return
    print('PSRAM sync-burst probe log: version %d, LC %d, burst-write latency WL %d, %d launches, %d records%s' % (
        h['version'], h['lc'], h['wl'], h['launches'], h['records'], '' if h['valid'] else ' (HEADER CHECKSUM BAD)'))
    print('last header: launch %d, %s step %d pass %d, %d s, last progress at %d s; steps hung before: %s%s' % (
        h['launch'], {1: 'running', 2: 'stopped (START) after'}.get(h['state'], '?'), h['step'], h['pass'],
        h['seconds'], h['last_progress'],
        ', '.join(str(k + 1) for k in range(11) if h['hung_mask'] >> k & 1) or 'none',
        '; this launch resumed after hung step %d' % h['resumed'] if h['resumed'] else ''))
    if h['state'] == 1 and h['step_words']:
        print('  (the step running at the end: %d words written, %d errors, not in a record)' % (h['step_words'], h['step_errors']))
    for L in sorted(per):
        print('\nlaunch %d:' % L)
        print('  step                       recs  written      checked      errors  status                 most clk_mem w4/w8/r4/r8/w1')
        for st in sorted(per[L]):
            s = per[L][st]
            clk = '/'.join('-' if s[k] is None else '%d' % s[k] for k in ('w4', 'w8', 'r4', 'r8', 'w1'))
            print('  %2d %-22s %4d %12d %12d %7d  %-22s %s' % (
                st, STEPS.get(st, '?'), s['records'], s['written'], s['checked'], s['errors'],
                ', '.join('%s x%d' % kv for kv in s['statuses'].items()), clk))
        v = verdict[L]
        print('  bar (0 errors, >= 1e9 words in each of 3-7, 1/2/8 clean): %s' % (
            'PASS' if v['pass'] else 'not met: steps ' + ', '.join(map(str, v['failing_steps']))))
    errs = [r for r in h['record_list'] if not r.get('bad') and r['errors']]
    if errs:
        print('\nrecords with errors (first error each):')
        for r in errs[:40]:
            f = r['first']
            print('  launch %d pass %d step %d%s: %d errors; lanes %s banks %s positions %s; 0->1 %08x 1->0 %08x; '
                  'first: %s%s at region word %06x expected %08x read %08x' % (
                      r['launch'], r['pass'], r['step'], ' (wlat %d)' % r['wlat'] if r['step'] >= 9 else '', r['errors'],
                      r['lanes'], r['banks'], r['positions'], r['bits_0to1'], r['bits_1to0'],
                      f['op'], ' (CPU stream)' if f['cpu'] else '', f['addr'], f['expected'], f['read']))
    if '--records' in sys.argv:
        print('\nrecords:')
        for r in h['record_list']:
            print('  ', r)


if __name__ == '__main__':
    main()
