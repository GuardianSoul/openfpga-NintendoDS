#!/usr/bin/env python3
"""Read-only frozen gxfeed observer interpreter. Publication frames are not DMA intervals."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import gx_packed

SCHEMA_SHA = 'b8510b4c5cbdd3149c95569a7c526e999fd7620d18fe99f691a92e5a6c82b10b'
MANIFEST = Path(__file__).resolve().parents[2] / 'docs/results/gx-public-driver-review-20261116/posted-gx-observer/manifest.json'
HEADER = 'window_begin window_end cycles reset idle other_owned dma_owned fast_owned cover_delta state_delta fast_state_delta go_delta post_partition_delta ack_carry return_carry'.split()
EVENT = 'grants fast_grants acks fast_acks returns_idle fast_returns_idle grant_ack_SYS fast_grant_ack_SYS grant_idle_SYS fast_grant_idle_SYS pregrant fast_pregrant missing_live_ack reset_aborts'.split()
GO = 'fast_GO_src_hit src_miss src_pw_wait post_wait post_accept other'.split()
OVERLAPS = ['pregrant_fabric_busy','pregrant_sound_side_busy','pregrant_read_ahead_busy','pregrant_pace_hold','blockedpost_bridge_busy','blockedpost_front_wait','blockedpost_busy_and_wait','blockedpost_bridge_request','blockedpost_bridge_is_posted','blockedpost_bridge_is_read','blockedpost_front_GXstall','blockedpost_spill_full','blockedpost_entry_pop','post_accept_event','global_bridge_busy_and_wait','global_bridge_busy']


def require(ok, message):
    if not ok:
        raise ValueError(message)


def interpret(text):
    require(hashlib.sha256(MANIFEST.read_bytes()).hexdigest() == SCHEMA_SHA, 'frozen schema changed')
    groups = []
    frame = None
    publications = []
    active_publication = None
    for lineno, line in enumerate(text.splitlines(), 1):
        marker = re.match(r'^\[(\d+)\] video frame (\d+):', line)
        if marker:
            frame = dict(time=int(marker[1]), frame=int(marker[2]), line=lineno)
        if 'WW port' in line:
            m = re.search(r'WW port\s+3f0100 <= 47585031 be f\b', line)
            if m:
                active_publication = dict(header_line=lineno, header_time=int(re.match(r'^\[(\d+)\]', line)[1]), publication_frame=frame.copy() if frame else None)
                publications.append(active_publication)
            commit = re.search(r'WW port\s+3f013c <= ([0-9a-fA-F]+) be f\b', line)
            if commit and int(commit[1],16) and active_publication is not None:
                active_publication['commit_line'] = lineno
                active_publication['commit_time'] = int(re.match(r'^\[(\d+)\]', line)[1])
                active_publication['commit_frame'] = frame.copy() if frame else None
                active_publication = None
        if not line.startswith('gxfeed '):
            continue
        fields = {}
        for item in line.split()[1:]:
            require(re.fullmatch(r'[A-Za-z_]+=-?\d+', item) is not None, f'line {lineno}: bad field')
            k, v = item.split('=')
            require(k not in fields, f'line {lineno}: duplicate {k}')
            fields[k] = int(v)
            require(-(1 << 63) <= fields[k] < (1 << 63), 'integer overflow')
            require(fields[k] >= 0 or k.endswith('_delta'), 'negative counter')
        require('frame' in fields and fields.get('partial') in (0, 1), 'missing frame/partial')
        key = (fields.pop('frame'), fields.pop('partial'))
        if not groups or groups[-1]['key'] != key:
            require(len(groups) < 256, 'window bound exceeded')
            require(not groups or key[0] == groups[-1]['key'][0] + 1, 'frame gap/order')
            require(not groups or groups[-1]['key'][1] == 0, 'window after final partial')
            groups.append(dict(key=key, records={}))
        slot = None
        expected = None
        for name, count, keys in [('state',8,['state','all_dma','fast_gx']),('producer_state',7,['producer_state','cycles']),('blocked_post_release_resident',4,['blocked_post_release_resident','cycles']),('overlap_id',16,['overlap_id','cycles'])]:
            if name in fields:
                require(0 <= fields[name] < count, 'bin outside schema')
                slot, expected = (name, fields[name]), keys
                break
        if slot is None:
            for name, keys in [('header',HEADER),('events',EVENT),('go',GO)]:
                if set(fields) == set(keys):
                    slot, expected = name, keys
                    break
        require(slot is not None and set(fields) == set(expected), f'line {lineno}: unknown schema')
        require(slot not in groups[-1]['records'], 'duplicate record/bin')
        groups[-1]['records'][slot] = fields
    windows = []
    prior_ack = prior_return = end = aborts = fg = fa = fr = ack_span = return_span = 0
    incomplete = []
    for i, group in enumerate(groups):
        r = group['records']
        if len(r) != 38:
            require(i == len(groups)-1, 'incomplete interior window')
            incomplete.append(dict(frame=group['key'][0], records=len(r), expected=38))
            continue
        h, e, g = r['header'], r['events'], r['go']
        def check(ok, msg):
            require(ok, f'frame {group["key"][0]}: {msg}')
        check(h['window_begin'] == end and h['window_end']-end == h['cycles'], 'window continuity/cycles')
        end = h['window_end']
        check(all(h[k] == 0 for k in HEADER if k.endswith('_delta')), 'nonzero delta')
        check(sum(h[k] for k in ['reset','idle','other_owned','dma_owned']) == h['cycles'], 'coverage')
        states = [r['state',j] for j in range(8)]
        check(sum(x['all_dma'] for x in states) == h['dma_owned'], 'state partition')
        check(sum(x['fast_gx'] for x in states) == h['fast_owned'], 'fast state partition')
        check(states[0]['all_dma'] == 0 and all(x['fast_gx'] <= x['all_dma'] for x in states), 'state subsets')
        check(sum(r['producer_state',j]['cycles'] for j in range(7)) == h['cycles']-h['reset'], 'producer partition')
        check(sum(g.values()) == states[1]['fast_gx'], 'GO partition')
        check(sum(r['blocked_post_release_resident',j]['cycles'] for j in range(4)) == g['post_wait'], 'post partition')
        check(0 <= h['ack_carry'] <= h['return_carry'] <= 1, 'carry range')
        check(prior_return+e['grants']-e['returns_idle']-h['return_carry'] == e['reset_aborts'], 'return carry balance')
        check(0 <= prior_ack+e['grants']-e['acks']-h['ack_carry'] <= e['reset_aborts'], 'ack carry balance')
        prior_ack, prior_return = h['ack_carry'], h['return_carry']
        aborts += e['reset_aborts']
        fg += e['fast_grants']; fa += e['fast_acks']; fr += e['fast_returns_idle']
        check(0 <= fg-fa <= prior_ack+aborts and 0 <= fg-fr <= prior_return+aborts, 'fast cumulative carry bounds')
        check(e['missing_live_ack'] == 0, 'ack without live grant')
        for k in ['grants','acks','returns_idle','grant_ack_SYS','grant_idle_SYS','pregrant']:
            check(e['fast_'+k] <= e[k], f'fast subset {k}')
        check(e['pregrant'] <= h['cycles']-h['reset'], 'pregrant bound')
        for count, span in [('acks','grant_ack_SYS'),('returns_idle','grant_idle_SYS')]:
            for prefix in ['', 'fast_']:
                n, s = e[prefix+count], e[prefix+span]
                check(s >= n and (n != 0 or s == 0), 'closed span count')
        ack_span += e['grant_ack_SYS']; return_span += e['grant_idle_SYS']
        check(ack_span <= end and return_span <= end, 'cumulative serial spans')
        o = [r['overlap_id',j]['cycles'] for j in range(16)]
        check(all(x <= e['fast_pregrant'] for x in o[:4]), 'pregrant overlap bound')
        check(all(x <= g['post_wait'] for x in o[4:13]), 'post overlap bound')
        check(max(0,o[4]+o[5]-g['post_wait']) <= o[6] <= min(o[4],o[5]), 'intersection bound')
        check(o[13] == g['post_accept'] and o[6] <= o[14] <= o[15] <= h['cycles']-h['reset'] and o[4] <= o[15], 'global/accept overlap bound')
        windows.append(dict(frame=group['key'][0], partial=group['key'][1], **h, **e, **g,
                            states=states, producer_states=[r['producer_state',j]['cycles'] for j in range(7)],
                            blocked_post_release_resident=[r['blocked_post_release_resident',j]['cycles'] for j in range(4)],
                            overlaps=dict(zip(OVERLAPS,o))))
    packet_error = None
    try:
        # Startup writes before the first fresh magic are not packet commits.
        start = re.search(r'^.*WW port\s+3f0100 <= 47585031 be f\b.*$', text, re.M)
        rows = gx_packed.decode_log(text[start.start():]) if start else []
        packet_rows = gx_packed.validate(rows) if len(rows) == 18 else []
    except ValueError as exc:
        if str(exc) != 'incomplete packet at end of log':
            raise
        rows, packet_rows, packet_error = [], [], str(exc)
    by_frame = {w['frame']:w for w in windows}
    for p in publications:
        f = p['publication_frame']
        p['observer_window_frame'] = f['frame'] if f and f['frame'] in by_frame else None
        c = p.get('commit_frame')
        p['commit_observer_window_frame'] = c['frame'] if c and c['frame'] in by_frame else None
    complete = bool(windows and windows[-1]['partial'] and not incomplete and len(packet_rows) == 18 and len(publications) == 18)
    return dict(status='COMPLETE_VALIDATED' if complete else 'PROVISIONAL', schema_sha256=SCHEMA_SHA,
                windows=windows, incomplete_windows=incomplete, packets=packet_rows, publications=publications,
                packet_error=packet_error, expected_packets=18, committed_packets=len(rows),
                acceptance='Root owns canonical/physical/card acceptance; this validates accounting only.',
                limits=['Publication frames include CPU result publication, not exact timed DMA intervals.',
                        'Overlaps are independent predicates; no sum or causal allocation.',
                        'Carried spans are charged to endpoint windows; no per-window duration cap.',
                        'Fast carry type is unlogged; only cumulative abort-bounded checks are possible.'])


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('input',type=Path)
    a = p.parse_args()
    require(a.input.stat().st_size <= 64*1024*1024, 'input exceeds 64MiB')
    data = a.input.read_bytes()
    result = interpret(data.decode())
    result['input_sha256'] = hashlib.sha256(data).hexdigest()
    print(json.dumps(result,indent=2))

if __name__ == '__main__':
    main()
