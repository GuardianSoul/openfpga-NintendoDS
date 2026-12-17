#!/usr/bin/env python3
"""Stage a public DS release locally, from a passed Jenkins fit: nothing is pushed or published.

    python3 tools/ds/stage_release.py --build 3797 --ref 610dd6af2 --version 0.5.5 \
        --boot build/coordinator/ndsplay057b-test/p/Assets/nds/GuardianSoul.NDSPlay057b/nds_boot.bin \
        --notes docs/release-notes-0.5.5-notoon.md --out build/release-0.5.5-notoon

Steps (docs/public-release.md):
1. Fetch the fit's archived artifacts (result.txt, package/NDS.zip); refuse unless timing PASS.
2. Lay the package out as package_release.py expects (SD/...), add the tested boot ROM, and optionally
   rewrite interact.json from another ref's tools/ds/settings.py (--settings-ref: Core Settings changes are
   packaging only, the bitstream is unchanged) and add the Pocket display modes to video.json.
3. tools/ds/package_release.py -> GuardianSoul.NintendoDS_<version>_<date>.zip.
4. scripts/export_release.py --ref <ref> --git --check-data roms/ -> <out>/public (the corresponding source).
5. Source tarball: git archive of the export plus BUILD-INFO.txt, gzip -9n (root/root, no names).
6. tools/ds/check_release_assets.py on both assets; copy the release notes.
It prints the publish commands at the end; it never runs them.
"""
import argparse
import datetime
import hashlib
import importlib.util
import json
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DISPLAY_MODES = [{'id': i} for i in ('0x40', '0x30', '0x20', '0x41', '0x42', '0x10')]


def run(cmd, **kw):
    print('+', ' '.join(str(c) for c in cmd), flush=True)
    return subprocess.run(cmd, check=True, **kw)


def sha(p):
    return hashlib.sha256(Path(p).read_bytes()).hexdigest()


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--build', type=int, required=True, help='nds-fit Jenkins build number (timing PASS)')
    ap.add_argument('--ref', required=True, help='export source ref (the bitstream source, privacy-cleared)')
    ap.add_argument('--version', required=True)
    ap.add_argument('--date', default=datetime.date.today().isoformat())
    ap.add_argument('--boot', type=Path, required=True, help='nds_boot.bin the tested card carried')
    ap.add_argument('--settings-ref', help='take interact.json from this ref\'s tools/ds/settings.py')
    ap.add_argument('--no-display-modes', action='store_true')
    ap.add_argument('--notes', type=Path, required=True)
    ap.add_argument('--out', type=Path, required=True)
    a = ap.parse_args()

    out = a.out.resolve()
    if out.exists():
        sys.exit(f'{out} exists: remove it first')
    out.mkdir(parents=True)
    work = out/'work'
    work.mkdir()

    # 1. artifacts
    arch = work/'archive.zip'
    with open(arch, 'wb') as f:
        run([ROOT/'tools/jenkins/queue-nds-fit.sh', 'artifact', str(a.build), '*zip*/archive.zip'], stdout=f)
    with zipfile.ZipFile(arch) as z:
        names = z.namelist()
        res = [n for n in names if n.endswith('/result.txt')]
        pkg = [n for n in names if n.endswith('/package/NDS.zip')]
        if len(res) != 1 or len(pkg) != 1:
            sys.exit(f'#{a.build}: expected one result.txt and one package/NDS.zip, got {res} {pkg}')
        (work/'result.txt').write_bytes(z.read(res[0]))
        (work/'NDS.zip').write_bytes(z.read(pkg[0]))
    result = (work/'result.txt').read_text()
    if 'timing PASS' not in result:
        sys.exit(f'#{a.build} is not timing PASS:\n' + result.splitlines()[0])

    # 2. package folder
    sd = work/'package/SD'
    sd.mkdir(parents=True)
    with zipfile.ZipFile(work/'NDS.zip') as z:
        z.extractall(sd)
    (sd/'NDS-INSTALL.md').unlink(missing_ok=True)
    cores = list((sd/'Cores').iterdir())
    if len(cores) != 1:
        sys.exit(f'expected one core in the package, got {cores}')
    core = cores[0]
    plat = next(p.stem for p in (sd/'Platforms').glob('*.json'))
    bootdir = sd/'Assets'/plat/core.name
    bootdir.mkdir(parents=True, exist_ok=True)
    shutil.copy2(a.boot, bootdir/'nds_boot.bin')
    if a.settings_ref:
        src = subprocess.run(['git', 'show', f'{a.settings_ref}:tools/ds/settings.py'], cwd=ROOT,
                             check=True, capture_output=True, text=True).stdout
        with tempfile.TemporaryDirectory() as td:
            mod = Path(td)/'settings_ref.py'
            mod.write_text(src)
            spec = importlib.util.spec_from_file_location('settings_ref', mod)
            m = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(m)
            variables = m.interact_variables()
        (core/'interact.json').write_text(json.dumps(
            {'interact': {'magic': 'APF_VER_1', 'variables': variables, 'messages': []}}, indent=2) + '\n')
        print(f'interact.json from {a.settings_ref}:', ', '.join(v['name'] for v in variables))
    if not a.no_display_modes:
        vj = json.loads((core/'video.json').read_text())
        vj['video'].setdefault('display_modes', DISPLAY_MODES)
        (core/'video.json').write_text(json.dumps(vj, indent=2) + '\n')

    # 3. release zip
    run([sys.executable, ROOT/'tools/ds/package_release.py', work/'package', '--result', work/'result.txt',
         '--version', a.version, '--date', a.date, '--output', out], cwd=ROOT)
    zips = list(out.glob(f'GuardianSoul.NintendoDS_{a.version}_*.zip'))
    if len(zips) != 1:
        sys.exit(f'expected one release zip in {out}, got {zips}')
    zpath = zips[0]

    # 4. source export
    roms = ROOT/'roms'
    cmd = [sys.executable, ROOT/'scripts/export_release.py', out/'public', '--git', '--ref', a.ref]
    if roms.is_dir():
        cmd += ['--check-data', roms]
    run(cmd, cwd=ROOT)

    # 5. source tarball
    commit = subprocess.run(['git', 'rev-parse', a.ref], cwd=ROOT, check=True, capture_output=True,
                            text=True).stdout.strip()
    info = work/'BUILD-INFO.txt'
    info.write_text(f'Nintendo DS core {a.version} for Analogue Pocket\n'
                    f'Bitstream: nds-fit build #{a.build}, {result.splitlines()[0].strip()}\n'
                    f'Source: this tree (workspace commit {commit[:12]}).\n'
                    f'Build: scripts/build_ds.sh (see BUILDING.md); bitstream.rbf_r sha256 '
                    f'{sha(next((ROOT/out).glob("work/package/SD/Cores/*/bitstream.rbf_r")))}\n')
    tar = out/f'{zpath.stem}_source.tar'
    run(['git', 'archive', '--format=tar', f'--prefix=openfpga-NintendoDS-{a.version}/',
         f'--add-file={info}', '-o', tar, 'HEAD'], cwd=out/'public')
    run(['gzip', '-9n', tar])
    tgz = Path(str(tar) + '.gz')

    # 6. checks + notes
    run([sys.executable, ROOT/'tools/ds/check_release_assets.py', zpath, tgz], cwd=ROOT)
    shutil.copy2(a.notes, out/'release-notes.md')
    for p in (zpath, tgz):
        print(f'{p.name}  sha256 {sha(p)}')
    print(f'\nStaged in {out}. Nothing was pushed or published. To publish (the maintainer's go only):\n'
          f'  1. push {out}/public onto GuardianSoul/openfpga-NintendoDS main as GuardianSoul (docs/public-release.md)\n'
          f'  2. gh release create v{a.version} --repo GuardianSoul/openfpga-NintendoDS '
          f'--title "Nintendo DS {a.version}" --notes-file {out}/release-notes.md {zpath} {tgz}')


if __name__ == '__main__':
    main()
