#!/usr/bin/env python3
"""Per-stage CPU of an async-profiler CPU profile split by thread, sampled every 10 ms.

Usage: python3 cpu_stages.py CPU_COLLAPSED SECONDS
CPU_COLLAPSED is jfrconv --cpu -t -o collapsed output; SECONDS is the profiled wall time. Uses the stage mapping of
wall_stages.py (next to this file) and prints the JVM's total CPU in cores, each stage's share of the JVM's CPU and
of one core with its top three stack signatures, then the 15 heaviest (stage, signature) pairs. Threads outside
the stages are grouped by name without trailing digits. Standard library only.
"""
import collections
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from wall_stages import LINE, signature, stage  # noqa: E402

INTERVAL_S = 0.01

path, secs = sys.argv[1], float(sys.argv[2])
per = collections.Counter()
sig = collections.defaultdict(collections.Counter)
allsig = collections.Counter()
total = 0
for line in open(path):
    m = LINE.match(line.rstrip("\n"))
    if not m:
        # Samples without a thread name still count towards the JVM's total.
        total += int(line.rsplit(" ", 1)[1])
        continue
    name, stack, n = m.group(1), m.group(3), int(m.group(4))
    total += n
    s = stage(name, stack) or "other: " + re.sub(r"\d+$", "", name)
    per[s] += n
    sg = signature(stack.split(";"))
    sig[s][sg] += n
    allsig[(s, sg)] += n
print(f"total samples {total} = {total * INTERVAL_S:.1f} CPU-s over {secs:.1f} s = {total * INTERVAL_S / secs:.2f} cores")
for s, n in per.most_common(30):
    print(f"\n{s}: {n} samples, {100 * n / total:.1f}% of JVM CPU, {n * INTERVAL_S / secs * 100:.1f}% of one core")
    if s.startswith(("S", "side")):
        for sg, k in sig[s].most_common(3):
            print(f"   {100 * k / n:5.1f}%  {sg[:230]}")
print("\nTOP 15 stacks overall (stage | deepest app frame -> callee -> leaf):")
for (s, sg), n in allsig.most_common(15):
    print(f"{100 * n / total:5.1f}%  {s} | {sg[:230]}")
