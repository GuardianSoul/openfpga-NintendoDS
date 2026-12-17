"""Mutation and incomplete-log checks using a retained observer log, no model runs."""
import os
from pathlib import Path
import unittest
import gxfeedprof as gx


@unittest.skipUnless(os.environ.get('GXFEED_FIXTURE'), 'set GXFEED_FIXTURE to retained complete run.log')
class ActualObserver(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.text = Path(os.environ['GXFEED_FIXTURE']).read_text()

    def test_complete(self):
        r = gx.interpret(self.text)
        self.assertEqual(r['status'], 'COMPLETE_VALIDATED')
        self.assertEqual(len(r['windows']), 76)
        self.assertEqual(len(r['packets']), 18)
        self.assertTrue(all(p['commit_observer_window_frame'] is not None for p in r['publications']))
        self.assertEqual(len(r['windows'][57]['overlaps']),16)

    def test_prefix(self):
        r = gx.interpret(self.text[:self.text.index('gxfeed frame=2 ')])
        self.assertEqual(r['status'], 'PROVISIONAL')
        self.assertEqual(r['committed_packets'],0)

    def test_trailing_group(self):
        cut = self.text.index('gxfeed frame=2 partial=0 state=0')
        r = gx.interpret(self.text[:cut])
        self.assertEqual(r['incomplete_windows'][0]['records'],1)

    def test_actual_mutations(self):
        original = next(s for s in self.text.splitlines() if s.startswith('gxfeed frame=57 partial=0 window_begin='))
        mutations = [original.replace('cover_delta=0','cover_delta=1'),
                     original.replace('ack_carry=0','ack_carry=1'),
                     original.replace('cycles=1120380','cycles=1120381'),
                     original+' invented=0']
        event = next(s for s in self.text.splitlines() if s.startswith('gxfeed frame=57 partial=0 grants='))
        mutations.append(event.replace('grant_ack_SYS=6065','grant_ack_SYS=0',1))
        for changed in mutations:
            base = event if changed.startswith('gxfeed frame=57 partial=0 grants=') else original
            with self.subTest(changed=changed), self.assertRaises(ValueError):
                gx.interpret(self.text.replace(base,changed,1))
        line = 'gxfeed frame=57 partial=0 overlap_id=15 '
        actual = next(s for s in self.text.splitlines() if s.startswith(line))
        with self.assertRaises(ValueError):
            gx.interpret(self.text.replace(actual,actual+'\n'+actual,1))
        with self.assertRaises(ValueError):
            gx.interpret(self.text.replace(actual+'\n','',1))
        state = next(s for s in self.text.splitlines() if s.startswith('gxfeed frame=57 partial=0 state=1 '))
        with self.assertRaises(ValueError):
            gx.interpret(self.text.replace(state,state.replace('fast_gx=','fast_gx=9'),1))


if __name__ == '__main__':
    unittest.main()
