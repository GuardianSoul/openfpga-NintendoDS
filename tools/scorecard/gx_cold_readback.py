#!/usr/bin/env python3
"""Read-only packed-GX endpoint report. No source/model acceptance is inferred."""
import argparse
import csv
import hashlib
import json
from pathlib import Path
import re
import gx_packed as gx
from compare_gx_packed import ds_rows, summarize


def report(log, capture, lineage):
    for key in ('source_sha', 'model_sha256', 'profile', 'rom_sha256', 'boot', 'readout'):
        if not lineage.get(key):
            raise ValueError('missing lineage: ' + key)
    if not re.fullmatch(r'[0-9a-f]{40}', lineage['source_sha']):
        raise ValueError('require full source SHA')
    for key in ('model_sha256', 'rom_sha256'):
        if not re.fullmatch(r'[0-9a-f]{64}', lineage[key]):
            raise ValueError('require SHA256: ' + key)
    if lineage['rom_sha256'] != '22a7821b7b80e97fbcf4944d47133aa5c3548cd0acbffd72199fea1710e105aa':
        raise ValueError('wrong retained counterpart ROM')
    if lineage['boot'] != 'cold' or lineage['readout'] != 'passive-write-watch':
        raise ValueError('require cold boot and passive write watch')
    # Startup stores can precede the first protocol header. Discard only
    # watched-window writes preceding it; retain every later write.
    lines = log.splitlines(keepends=True)
    first = next((i for i,l in enumerate(lines) if re.search(
        r'WW port\s+0*3f0100 <= 47585031 be f\b', l)), None)
    if first is None:
        raise ValueError('no packet header; cold dump_frame is not a readout')
    measured = gx.validate(gx.decode_log(''.join(lines[first:])))
    reference = ds_rows(list(csv.DictReader(capture.splitlines())))
    differences = [{key: r[key] for key in ('body','n','rep')} | {
        endpoint + '_minus_ds': r[endpoint]-d[endpoint]
        for endpoint in ('dma_sys','idle_sys')}
        for r,d in zip(measured,reference)]
    return dict(status='REPORT_ONLY', acceptance='Not inferred: Root must verify actual lineage, canonical completion and clean harness summaries',
        lineage=lineage, log_sha256=hashlib.sha256(log.encode()).hexdigest(),
        capture_sha256=hashlib.sha256(capture.encode()).hexdigest(),
        units='Sampler TM0/TM1 F/1 ticks: DS system cycles. No harness SYS division applied.',
        ds_metadata='Commit and FNV reconstructed from frozen source; not DS-observed fields.',
        context='Shipping FAT wrapper and private RAM wrapper differ; no blanket tolerance.',
        measured=measured, reference=reference, differences=differences,
        measured_slopes=summarize(measured), reference_slopes=summarize(reference))


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--log',type=Path,required=True)
    p.add_argument('--capture',type=Path,required=True)
    p.add_argument('--capture-sha256',required=True)
    p.add_argument('--lineage',type=Path,required=True)
    a=p.parse_args()
    if hashlib.sha256(a.capture.read_bytes()).hexdigest()!=a.capture_sha256:
        p.error('capture digest mismatch')
    print(json.dumps(report(a.log.read_text(),a.capture.read_text(),json.loads(a.lineage.read_text())),indent=2))

if __name__=='__main__':
    main()
