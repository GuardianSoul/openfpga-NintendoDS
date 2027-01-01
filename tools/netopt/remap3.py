#!/usr/bin/env python3
"""remap3.py: remap.py a third time (seed letters KKK), behind sooner.py, whose added cells it maps anew as well: on other windows again, held to the late paths
sooner.py works on (run.sh gives it hotsoon.txt), and with a higher price for time: the risk of those ends may grow by 2, not 0.2, for each ALM saved, because
sooner.py's last ALMs buy back 8 each. The same arguments, rules and settings; NETOPT_REMAP_ROUNDS3 has its rounds, NETOPT_REMAP_RISK3 its price."""
import os, random, sys, types
os.environ['NETOPT_REMAP_ROUNDS'] = os.environ.get('NETOPT_REMAP_ROUNDS3') or '50,25,s,60,35,18,s,12,s,40,20,s,60,30,15,s'
os.environ['NETOPT_REMAP_RISK'] = os.environ.get('NETOPT_REMAP_RISK3') or '2'
import remap
remap.random = types.SimpleNamespace(Random=lambda j: random.Random(j + 200))
# two recipes more, which the first two passes lack: on 240 windows of NDSPlay108's netlist behind KK they add 1.6 and 0.5 ALMs to the 15.6 found in time
remap.RECIPES.update({'synch2 q': 'strash; &get -n; &synch2; &put; read_lut p2.lib; if -a; ' + remap.END,
                      'less deep': 'read_lut mean.lib; mfs2 -a -e -W 10 -F 400 -D 0 -M 8000 -L 200; ' + remap.END})
if __name__ == '__main__': remap.main(sys.argv)
