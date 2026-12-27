#!/usr/bin/env python3
"""Per-thread CPU of a mongod's connection threads, from a mongod-thread-top.sh capture.

Usage: python3 mongod_thread_top.py TOP_FILE START END
TOP_FILE is the batch output of top -H; START and END (HH:MM:SS, the clock top prints) bound the replay. Over the
snapshots in that range, prints the median and p90 of the busiest conn* thread's %CPU and the median of the
second busiest, then every eighth snapshot with its three busiest conn* threads and the sum over all conn* threads
(100 = one core). Standard library only.
"""
import re
import statistics
import sys

THREAD = re.compile(r"\s*(\d+)\s+\S+\s+\S+\s+\S+\s+\S+\s+\S+\s+\S+\s+\S\s+([\d.]+)\s+[\d.]+\s+\S+\s+(.+)$")

path, start, end = sys.argv[1], sys.argv[2], sys.argv[3]
out = []
for f in open(path).read().split("top - ")[1:]:
    t = f.split()[0]
    th = []
    for line in f.splitlines():
        m = THREAD.match(line)
        if m and m.group(3).startswith("conn"):
            th.append((float(m.group(2)), m.group(3).strip()))
    th.sort(reverse=True)
    if start <= t <= end:
        out.append((t, th[:3], sum(v for v, _ in th)))
if not out:
    sys.exit(f"mongod_thread_top: no snapshot in {path} between {start} and {end}")
tops = [x[1][0][0] for x in out if x[1]]
seconds = [x[1][1][0] for x in out if len(x[1]) > 1]
print("samples", len(out), "top conn thread %: median", statistics.median(tops), "p90", sorted(tops)[int(.9 * len(tops))],
      "| 2nd thread median", statistics.median(seconds))
for t, th, s in out[::8]:
    print(t, " ".join(f"{n}:{v:.0f}" for v, n in th), f"sum {s:.0f}")
