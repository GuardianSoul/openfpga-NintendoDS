#!/usr/bin/env python3
"""Turn a packaged DS build into the public release zip (docs/public-release.md).

Takes the package folder that scripts/build_ds.sh writes with
tools/ds/package.py (only when timing passed) and makes
GuardianSoul.NintendoDS_<version>_<date>.zip, Analogue's recommended name,
the way openfpga-PlayStation's scripts/package_release.py does for the PlayStation core:

- the core is renamed to GuardianSoul.NintendoDS on platform nds, with the
  public metadata and info text;
- the boot ROM moves to Assets/nds/GuardianSoul.NintendoDS/;
- the platform, its image, the core icon, the GPL-3 text and every licence
  the bitstream needs go in;
- Cores/GuardianSoul.NintendoDS/updaters.json declares the AI tools used
  (Analogue's "declare_ai" list).

It refuses a build whose result.txt doesn't say timing PASS, a diagnostics
core, a missing save or boot ROM slot, a package whose cheats or cartridge power
don't match the build's switches (result.txt's SWITCHES line), or any workspace name left in the
package, binaries included. Before uploading, run tools/ds/check_release_assets.py
on the zip and the source tarball: it also reads the archives' metadata. Workspace test builds keep their own names (tools/ds/package.py).

  python3 tools/ds/package_release.py build/ds/package --result build/ds/result.txt --version 0.5.0-rc1
"""
import argparse
import datetime
import hashlib
import json
from pathlib import Path
import re
import shutil
import sys
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from about import ABOUT  # noqa: E402
import pocket_image  # noqa: E402
import switches  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
AUTHOR = 'GuardianSoul'
SHORTNAME = 'NintendoDS'
CORE = f'{AUTHOR}.{SHORTNAME}'
REPO = f'https://github.com/{AUTHOR}/openfpga-NintendoDS'
PLATFORM = 'nds'
SOURCE_CORES = ('GuardianSoul.NintendoDS', CORE)        # the workspace packager's core id (and its named builds, GuardianSoul.NintendoDSPlayRC1), and the public one
SOURCE_PLATFORMS = ('ds', PLATFORM)
LICENSES = (                               # (source, name in the core's licenses folder)
    (ROOT/'licenses/MIT.txt', 'MIT.txt'),
    (ROOT/'licenses/Apache-2.0.txt', 'Apache-2.0.txt'),
    (ROOT/'rtl/apf/MIRLO64-NOTICE.txt', 'MIRLO64-NOTICE.txt'),
    (ROOT/'rtl/serv/LICENSE', 'SERV-LICENSE.txt'),
    (ROOT/'THIRD_PARTY_NOTICES.md', 'THIRD_PARTY_NOTICES.md'),
)
PLATFORM_JSON = {'platform': {'category': 'Handheld', 'name': 'Nintendo DS', 'year': 2004, 'manufacturer': 'Nintendo'}}
# workspace author names (none left in the public tree) and private paths
PRIVATE = re.compile('|'.join([*(re.escape(c.split('.')[0]) for c in SOURCE_CORES if not c.startswith(AUTHOR)),
                               r'/(?:home|run/media|tmp)/']), re.I)


AI_TOOLS = ['Claude', 'Codex']     # the agents that wrote this core (AGENTS.md); README states the same


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('package', type=Path, help='tools/ds/package.py output folder (holds SD/)')
    parser.add_argument('--result', type=Path, required=True, help="build_ds.sh's result.txt")
    parser.add_argument('--version', required=True)
    parser.add_argument('--date', default=datetime.date.today().isoformat())
    parser.add_argument('--without-cheats', action='store_true',
                        help='the build has CHEATS 1, the package leaves them out (package.py --without-cheats)')
    parser.add_argument('--output', type=Path, default=ROOT/'build/release')
    args = parser.parse_args()
    if not re.fullmatch(r'\d+\.\d+\.\d+(-rc\d+)?', args.version): parser.error('version must look like 0.5.0 or 0.5.0-rc1')
    result = args.result.read_text()
    if not re.search(r'timing PASS', result): parser.error(f'{args.result}: timing did not pass')
    package = args.package.resolve()
    cores = [c for c in (package/'SD/Cores').iterdir() if c.name.startswith(SOURCE_CORES)]
    if len(cores) != 1: parser.error(f'expected one of {SOURCE_CORES} in {package}/SD/Cores')
    source_platform = next((p for p in SOURCE_PLATFORMS if (package/f'SD/Platforms/{p}.json').is_file()), None)
    if not source_platform: parser.error('package has no DS platform')

    out = args.output.resolve(); sd = out/'SD'
    if sd.exists(): shutil.rmtree(sd)
    core = sd/'Cores'/CORE
    shutil.copytree(cores[0], core)
    def load(name): return json.loads((core/name).read_text())
    def write(name, value): (core/name).write_text(json.dumps(value, indent=2)+'\n')

    data = load('data.json')
    slots = {int(str(s['id']), 0): s for s in data['data']['data_slots']}
    if 11 in slots: parser.error('diagnostics slot present: package a normal build, not NDSDiag')
    if 10 not in slots or not slots[10].get('nonvolatile'): parser.error('save slot missing')
    if 12 not in slots or slots[12].get('filename') != 'nds_boot.bin': parser.error('boot ROM slot missing')
    boot = package/'SD/Assets'/source_platform/cores[0].name/'nds_boot.bin'
    if not boot.is_file(): parser.error(f'{boot} missing')
    sw = switches.from_result(result) or switches.read()      # an older result.txt: this checkout's source
    program = boot.with_name('nds_cheat.bin')
    has_cheats = (15 in slots and slots[15].get('filename') == 'nds_cheat.bin' and 16 in slots
                  and program.is_file() and program.stat().st_size == 16384 and (package/'SD/Assets/cheats').is_dir())
    if args.without_cheats:                # said twice, here and to package.py, so that neither happens by accident
        if 15 in slots or 16 in slots or program.exists() or (package/'SD/Assets/cheats').exists():
            parser.error('--without-cheats, but the package has cheats: package.py --without-cheats')
    elif sw['CHEATS'] and not has_cheats:
        parser.error('CHEATS is 1, but the cheat program or a slot of it (15, 16) is missing: package.py --cheats')
    if not sw['CHEATS'] and (15 in slots or 16 in slots): parser.error('CHEATS is 0, but the package has the cheat slots')
    power = load('core.json')['core']['framework']['hardware'].get('cartridge_adapter', -1)
    if bool(sw['GBA_CART']) != (power == 0):
        parser.error(f"GBA_CART is {sw['GBA_CART']}, but cartridge_adapter is {power}: package.py {'with' if sw['GBA_CART'] else 'without'} --gba-cart")
    (sd/'Assets'/PLATFORM/CORE).mkdir(parents=True)
    shutil.copyfile(boot, sd/'Assets'/PLATFORM/CORE/'nds_boot.bin')
    cheats = 16 in slots                   # package.py --cheats: its program, the console file and the lists' empty folder
    if cheats:
        shutil.copyfile(boot.with_name('nds_cheat.bin'), sd/'Assets'/PLATFORM/CORE/'nds_cheat.bin')
        shutil.copytree(package/'SD/Assets/cheats', sd/'Assets/cheats')

    meta = load('core.json')
    # APF caps core.json descriptions at 63 characters.
    meta['core']['metadata'].update(platform_ids=[PLATFORM, 'gba'] + ['cheats'] * cheats, shortname=SHORTNAME,
        description='A Nintendo DS core for the Analogue Pocket', author=AUTHOR, url=REPO,
        version=args.version, date_release=args.date)
    write('core.json', meta)
    # Analogue's AI-use declaration: Cores/<core id>/updaters.json lists the AI tools the core was made with
    write('updaters.json', {'declare_ai': AI_TOOLS})
    (core/'info.txt').write_text(ABOUT.format(author=AUTHOR, repo=REPO))

    shutil.copyfile(ROOT/'LICENSE', core/'LICENSE.txt')
    notices = core/'licenses'; shutil.rmtree(notices, ignore_errors=True); notices.mkdir()
    for source, name in LICENSES: shutil.copyfile(source, notices/name)
    (core/'icon.bin').write_bytes(pocket_image.encode(ROOT/'support/pocket-art/core-icon.png', (36, 36)))

    (sd/'Platforms/_images').mkdir(parents=True)
    (sd/'Platforms'/f'{PLATFORM}.json').write_text(json.dumps(PLATFORM_JSON, indent=2)+'\n')
    (sd/'Platforms/_images'/f'{PLATFORM}.bin').write_bytes(
        pocket_image.encode(ROOT/'support/pocket-art/ds-banner.png', (521, 165)))
    assets = sd/'Assets'/PLATFORM/'common'; assets.mkdir(parents=True)
    (assets/'PLACE-BIOS-AND-GAMES-HERE.txt').write_text(
        'Place your own DS BIOS and firmware dumps here: bios9.bin (4,096 bytes), bios7.bin (16,384 bytes) '
        'and firmware.bin (262,144 bytes on a DS or DS Lite, or 131,072 bytes dumped from a DSi or 3DS). '
        'These three can also go in a folder named bios here.\n'
        'Put your .nds games here too.\n'
        'No BIOS, firmware or game is included.\n')

    for path in sorted(sd.rglob('*')):     # binaries too: the bitstream and boot ROM carry strings
        if path.is_file():
            if PRIVATE.search(path.read_bytes().decode('latin-1')) or PRIVATE.search(str(path.relative_to(sd))):
                raise SystemExit(f'workspace name left in {path.relative_to(sd)}')
    archive_path = out/f'{CORE}_{args.version}_{args.date}.zip'
    with zipfile.ZipFile(archive_path, 'w', zipfile.ZIP_DEFLATED) as archive:
        for path in sorted(sd.rglob('*')):
            if path.is_file() or not any(path.iterdir()): archive.write(path, path.relative_to(sd))
    digest = lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
    (out/'release-report.json').write_text(json.dumps(dict(
        version=args.version, date=args.date, switches=sw, cheats=cheats, source_package=str(package),
        fit_result=[l for l in result.splitlines() if l.startswith('RESULT')],
        rbf_r_sha256=digest(core/'bitstream.rbf_r'), zip=archive_path.name, zip_sha256=digest(archive_path)), indent=2)+'\n')
    print(archive_path)


if __name__ == '__main__': main()
