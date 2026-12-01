# SPDX-License-Identifier: MIT
"""The game list page (docs/compat.js) groups game report issues into one
entry per game and region, and counts a problem report only when it says
what goes wrong and where.

  python3 -m unittest tools/compat_page/test_compat_page.py
"""
from pathlib import Path
import json
import re
import shutil
import subprocess
from tempfile import TemporaryDirectory
import unittest

ROOT = Path(__file__).resolve().parents[2]
NODE = shutil.which('node')
DOCS = next(p for p in (ROOT/'docs', ROOT/'release/docs') if (p/'compat.js').exists())
FORM = next(p for p in (ROOT/'.github', ROOT/'release/.github') if p.exists())/'ISSUE_TEMPLATE/compatibility.yml'
GAMES = '''# test list
CPUE\tUSA\tPokemon - Platinum Version (USA)
CPUE\tEurope\tPokemon - Platinum Version (Europe)
CPUP\tEurope\tPokemon - Platinum Version (Europe) (Rev 1)
IPKE\tUSA\tPokemon - HeartGold Version (USA)
AMCE\tUSA\tMario Kart DS (USA, Australia) (En,Fr,De,Es,It)
AMCP\tEurope\tMario Kart DS (Europe) (En,Fr,De,Es,It)
YKGE\tUSA\tKingdom Hearts - 358-2 Days (USA) (En,Fr)
AZEE\tUSA\tLegend of Zelda, The - Phantom Hourglass (USA) (En,Fr,Es)
'''
LABELS = {'game': 'Game', 'code': 'Game code', 'region': 'Region', 'version': 'Core version', 'status': 'Status',
          'kinds': 'What kind of problem', 'where': 'Where in the game', 'notes': 'What goes wrong'}


def form(**fields):
    return '\n\n'.join(f'### {LABELS[k]}\n\n{v or "_No response_"}' for k, v in fields.items())


def issue(number, labels=(), state_reason=None, user=None, **fields):
    return {'number': number, 'user': {'login': user or f'tester{number}'}, 'title': f'[Report] {fields["game"]}', 'body': form(**fields),
            'created_at': f'2026-11-{number:02d}T00:00:00Z', 'html_url': f'https://github.com/x/y/issues/{number}',
            'labels': [{'name': name} for name in ('compatibility', *labels)], 'state_reason': state_reason}


def problem(number, game='Mario Kart DS', status='Minor issues (small glitches)', kinds='Graphics glitches or lines',
            where='Shroom Ridge, last corner', notes='A black line flashes for one frame.', **rest):
    return issue(number, game=game, code=rest.pop('code', ''), region=rest.pop('region', 'USA'),
                 version=rest.pop('version', '0.5.4'), status=status, kinds=kinds, where=where, notes=notes, **rest)


@unittest.skipUnless(NODE, 'needs node')
class CompatPage(unittest.TestCase):
    def run_page(self, issues, seeds, games=GAMES, released=None, core=None, votes=None, latest=None):
        with TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            (tmp/'issues.json').write_text(json.dumps(issues))
            (tmp/'seeds.json').write_text(json.dumps(seeds))
            args = [NODE, str(ROOT/'tools/compat_page/compat_page.cjs'), str(tmp/'issues.json'), str(tmp/'seeds.json')]
            if votes is not None:
                (tmp/'votes.json').write_text(json.dumps(votes))
                args.append('--votes=' + str(tmp/'votes.json'))
            if latest is not None:
                (tmp/'latest.json').write_text(json.dumps(latest))
                args.append('--latest=' + str(tmp/'latest.json'))
            if released is not None:
                (tmp/'released.json').write_text(json.dumps(released))
                args.append('--released=' + str(tmp/'released.json'))
            if core is not None:
                args.append('--core=' + core)
            if games is not None:
                (tmp/'games.tsv').write_text(games)
                args.append(str(tmp/'games.tsv'))
            out = json.loads(subprocess.run(args, check=True, capture_output=True, text=True).stdout)
        return {(e['name'], e['region']): e for e in out['entries']}, out['search']

    def test_problem_fields_are_read(self):
        entries, _ = self.run_page([problem(1, kinds='Graphics glitches or lines, Slowdown or low frame rate',
                                            notes='Lines and a drop to 30 fps.')], [])
        mk = entries[('Mario Kart DS', 'USA')]
        self.assertEqual(mk['status'], 'Minor issues')
        self.assertEqual(mk['kinds'], ['graphics', 'slowdown'])
        self.assertEqual(mk['problems'][0], [{'kinds': ['graphics', 'slowdown'], 'where': 'Shroom Ridge, last corner',
                                              'text': 'Lines and a drop to 30 fps.'}])

    def test_problem_report_must_say_what_and_where(self):
        entries, _ = self.run_page([
            problem(1, status='Playable', kinds='Nothing: it plays fine', where='First cup', notes='All fine.'),
            problem(2, status="Doesn't boot", kinds='', where='', notes='broken'),               # says nothing
            problem(3, status='Major issues', kinds='Nothing: it plays fine', notes='It crashes a lot.'),  # no kind of problem
            problem(4, status='Major issues', where='', notes='It crashes after the first race.'),        # no where
        ], [])
        mk = entries[('Mario Kart DS', 'USA')]
        self.assertEqual(sorted(mk['vague']), [2, 3, 4])
        self.assertEqual((mk['status'], mk['tally']), ('Playable', {'Playable': 1}))   # vague reports don't count
        self.assertEqual(mk['kinds'], [])

    def test_boots_needs_where_but_no_problem_kind(self):
        entries, _ = self.run_page([problem(1, status='Boots', kinds='Nothing: it plays fine', where='Title screen',
                                            notes='Reached the title, not played further.')], [])
        self.assertEqual(entries[('Mario Kart DS', 'USA')]['status'], 'Boots')

    def test_old_reports_without_the_new_fields_still_count(self):
        old = issue(1, game='Mario Kart DS', code='', region='USA', version='0.5.4', status='Minor issues',
                    notes='Lines on Shroom Ridge at the start.')
        bare = issue(2, game='Mario Kart DS', code='', region='USA', version='0.5.4', status="Doesn't boot", notes='')
        entries, _ = self.run_page([old, bare], [])
        mk = entries[('Mario Kart DS', 'USA')]
        self.assertEqual((mk['tally'], mk['vague']), ({'Minor issues': 1, "Doesn't boot": 1}, []))

    def test_groups_by_code_and_name(self):
        entries, search = self.run_page([
            problem(1, game='Pokemon Platinum', code='NTR-CPUE-USA', region='USA'),
            problem(2, game='Pokémon Platinum Version', code='', region='USA', status='Playable', kinds='Nothing: it plays fine'),
            problem(3, game='Platinum', code='cpup', region='Europe'),
            problem(4, game='KH 358/2', code='YKGE', region='USA', status='Major issues', kinds='Crash or freeze'),
            problem(5, game='Spam', labels=('invalid',)),
            problem(6, game='Mario Kart DS', state_reason='not_planned'),
            problem(7, game='Unlisted Homebrew', region='Japan', code='ZZZJ'),
            problem(8, game='Zelda Phantom Hourglass', region='USA'),
        ], [{'game': 'Kingdom Hearts 358/2 Days', 'code': 'YKGE', 'status': 'Playable', 'version': '0.5.3',
             'problems': [{'kinds': ['none'], 'where': 'Missions', 'text': 'Full speed.'}]}])
        pt = entries[('Pokemon - Platinum Version', 'USA')]
        self.assertEqual(pt['numbers'], [2, 1])                 # the code and the spelling join one entry
        self.assertEqual(pt['status'], 'Playable')              # a tie goes to the newer report (#2)
        self.assertEqual(entries[('Pokemon - Platinum Version', 'Europe')]['numbers'], [3])
        kh = entries[('Kingdom Hearts - 358-2 Days', 'USA')]
        self.assertEqual((kh['numbers'], kh['status'], kh['kinds']), ([4, None], 'Major issues', ['crash']))
        self.assertEqual(entries[('The Legend of Zelda - Phantom Hourglass', 'USA')]['numbers'], [8])
        self.assertIn(('Unlisted Homebrew', 'Japan'), entries)
        self.assertNotIn(('Spam', 'USA'), entries)
        self.assertNotIn(('Mario Kart DS', 'USA'), entries)
        self.assertEqual(search[0], 'Pokemon - Platinum Version')

    def test_one_account_cannot_sway_a_game(self):
        entries, _ = self.run_page([
            problem(1, status='Playable', kinds='Nothing: it plays fine'),
            problem(2, status='Playable', kinds='Nothing: it plays fine'),
            problem(3, status='Major issues', kinds='Crash or freeze', user='troll'),
            problem(4, status='Major issues', kinds='Crash or freeze', user='Troll'),
            problem(5, status='Major issues', kinds='Crash or freeze', version='9.9', user='other'),
        ], [], released=['0.5.4', '0.5.3'])
        mk = entries[('Mario Kart DS', 'USA')]
        self.assertEqual(mk['numbers'], [4, 2, 1, 5])   # troll's newest only; 9.9 ranks last
        self.assertEqual(mk['status'], 'Playable')

    def test_fixed_report_no_longer_sets_status(self):
        fixed = {**problem(1, status='Major issues', kinds='Crash or freeze'), 'state': 'closed', 'state_reason': 'completed'}
        entries, _ = self.run_page([fixed, problem(2, status='Playable', kinds='Nothing: it plays fine')], [])
        self.assertEqual(entries[('Mario Kart DS', 'USA')]['status'], 'Playable')

    def test_status_on_one_core_version(self):
        reports = [problem(1, version='0.5.3', status='Major issues', kinds='Crash or freeze'),
                   problem(2, version='0.5.4', status='Playable', kinds='Nothing: it plays fine')]
        entries, _ = self.run_page(reports, [], released=['0.5.4', '0.5.3'], core='0.5.3')
        self.assertEqual(entries[('Mario Kart DS', 'USA')]['status'], 'Major issues')
        entries, _ = self.run_page(reports, [], released=['0.5.4', '0.5.3'], core='0.5.2')
        self.assertEqual(entries[('Mario Kart DS', 'USA')]['status'], '')

    def test_test_builds_count_once_released(self):
        seeds = [{'game': 'Mario Kart DS', 'code': 'AMCE', 'status': 'Playable', 'version': '0.5.5', 'tested': '0.5.5 test build',
                  'problems': [{'kinds': ['none'], 'where': 'Races', 'text': 'No lines seen.'}]}]
        votes = {'mariokartds|USA|0.5.4': {'Minor issues': 1}}
        entries, _ = self.run_page([], seeds, released=['0.5.4'], votes=votes)
        self.assertEqual(entries[('Mario Kart DS', 'USA')]['status'], 'Minor issues')   # players' votes on the release
        entries, _ = self.run_page([], seeds, released=['0.5.5', '0.5.4'], votes=votes)
        self.assertEqual(entries[('Mario Kart DS', 'USA')]['status'], 'Playable')

    def test_newest_version_decides_and_a_tie_goes_to_the_newest_vote(self):
        # The live case (2026-12-01): the maintainer's 0.5.5 test said Minor issues; a player then voted
        # Playable on 0.5.5. Older versions' votes and reports don't hold the status back.
        seeds = [{'game': 'Mario Kart DS', 'code': 'AMCE', 'status': 'Minor issues', 'version': '0.5.5', 'date': '2026-11-30',
                  'problems': [{'kinds': ['graphics'], 'where': 'Shroom Ridge', 'text': 'A black line flashes once.'}]},
                 {'game': 'Mario Kart DS', 'code': 'AMCE', 'status': 'Minor issues', 'version': '0.5.4', 'date': '2026-11-27',
                  'problems': [{'kinds': ['graphics'], 'where': 'Races', 'text': 'Black lines.'}]}]
        votes = {'mariokartds|USA|0.5.5': {'Playable': 1}, 'mariokartds|USA|0.5.4': {'Minor issues': 3}}
        released = ['0.5.5', '0.5.4']
        newer = {'mariokartds|USA|0.5.5': 1796130859677, 'mariokartds|USA|0.5.4': 1795000000000}
        mk = self.run_page([], seeds, released=released, votes=votes, latest=newer)[0][('Mario Kart DS', 'USA')]
        self.assertEqual((mk['status'], mk['version'], mk['tally'], mk['kinds']),
                         ('Playable', '0.5.5', {'Playable': 1, 'Minor issues': 1}, []))
        # A vote older than the maintainer's test loses the tie; without vote times, the worse status wins.
        older = {'mariokartds|USA|0.5.5': 1796000000000 - 3 * 86400000}
        self.assertEqual(self.run_page([], seeds, released=released, votes=votes, latest=older)[0][('Mario Kart DS', 'USA')]['status'],
                         'Minor issues')
        self.assertEqual(self.run_page([], seeds, released=released, votes=votes)[0][('Mario Kart DS', 'USA')]['status'], 'Minor issues')
        # Two Playable votes outvote the test, whenever they came.
        votes['mariokartds|USA|0.5.5'] = {'Playable': 2}
        self.assertEqual(self.run_page([], seeds, released=released, votes=votes)[0][('Mario Kart DS', 'USA')]['status'], 'Playable')

    def test_votes_decide_and_make_entries(self):
        entries, _ = self.run_page([problem(1, status='Playable', kinds='Nothing: it plays fine')], [], released=['0.5.4'], votes={
            'mariokartds|USA|0.5.4': {'Minor issues': 2},
            'pokemonheartgoldversion|USA|0.5.4': {'Boots': 1},
            'notalistedgame|USA|0.5.4': {'Playable': 3}})
        self.assertEqual(entries[('Mario Kart DS', 'USA')]['tally'], {'Minor issues': 2, 'Playable': 1})
        self.assertEqual(entries[('Mario Kart DS', 'USA')]['status'], 'Minor issues')
        self.assertEqual(entries[('Pokemon - HeartGold Version', 'USA')]['status'], 'Boots')
        self.assertNotIn(('notalistedgame', 'USA'), entries)

    def test_works_without_the_game_list(self):
        entries, _ = self.run_page([problem(1, code='AMCE'), problem(2, game='mario kart ds')], [], games=None)
        self.assertEqual(entries[('Mario Kart DS', 'USA')]['numbers'], [2, 1])

    def test_shipped_files_load_and_match_listed_games(self):
        seeds = json.loads((DOCS/'compatibility.json').read_text())
        entries, search = self.run_page([], seeds, (DOCS/'games.tsv').read_text())
        self.assertEqual(bool(entries), bool(seeds))   # the results list (the file is empty since 2026-12-01)
        self.assertEqual(search[0], 'Pokemon - Platinum Version')
        for (name, region), e in entries.items():
            self.assertTrue(e['status'], name)
            self.assertTrue(region or name == 'Chrono Trigger', f'{name} matches no listed game')
            self.assertEqual(e['vague'], [], name)   # every shipped problem says what and where
        for seed in seeds:
            for p in seed['problems']:
                self.assertTrue(p['kinds'] and p['where'] and p['text'], seed['game'])

    def test_shipped_data_is_public(self):
        # No e-mail addresses in the published page data (the release exporter
        # also stops on personal names and home paths).
        for path in (DOCS/'compatibility.json', DOCS/'compatibility.html', DOCS/'compat.js', FORM):
            text = path.read_text()
            self.assertNotRegex(text, r'[\w.+-]+@[\w-]+\.[\w.]+', path.name)

    def test_form_matches_the_page(self):
        text = FORM.read_text()
        labels = re.findall(r'^\s+label: (.+)$', text, re.M)
        for label in ('Game', 'Game code', 'Region', 'Core version', 'Status', 'What kind of problem',
                      'Where in the game', 'What goes wrong'):
            self.assertIn(label, labels)
        # The three problem fields are required.
        for field in ('kinds', 'where', 'notes', 'version', 'status'):
            block = text.split(f'id: {field}\n', 1)[1].split('- type:', 1)[0]
            self.assertIn('required: true', block, field)
        # Every kind the form offers is one the page knows.
        script = '''const C = require(process.argv[1]); console.log(JSON.stringify(C.KINDS.map((k) => k[1])));'''
        known = json.loads(subprocess.run([NODE, '-e', script, str(DOCS/'compat.js')], check=True,
                                          capture_output=True, text=True).stdout)
        offered = re.findall(r'^\s+- "?([^"\n]+)"?$', text.split('id: kinds', 1)[1].split('validations', 1)[0], re.M)
        self.assertEqual(offered, known)


if __name__ == '__main__':
    unittest.main()
