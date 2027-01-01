#!/usr/bin/env python3
"""remap2.py: remap.py once more, behind addin.py (seed letters KK), on windows the first pass did not take. The same arguments, rules and settings;
NETOPT_REMAP_ROUNDS2 has its rounds."""
import os, random, sys, types
os.environ['NETOPT_REMAP_ROUNDS'] = os.environ.get('NETOPT_REMAP_ROUNDS2') or '50,25,s,60,35,18,s,12,s,40,20,s,60,30,15,s'
import remap
remap.random = types.SimpleNamespace(Random=lambda j: random.Random(j + 100))
if __name__ == '__main__': remap.main(sys.argv)
