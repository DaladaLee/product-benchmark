#!/usr/bin/env python3
"""CPU-seconds of every sampled process over a run's replay, from the harness's per-second samples.

Usage: python3 cpu_seconds.py RUN_DIR...
RUN_DIR is a run's result directory with summary.json (rig/run-copy.sh) and sample-<role>.jsonl (rig/sample-host.sh).
A sample's cpu_pct is the process's rate since its previous sample, so its CPU-seconds are cpu_pct / 100 times
that interval. Sums the samples timestamped from startEpochMs to matchEpochMs (server start to the target holding
the backlog) and prints, per run and process (role, name, pid), the CPU-seconds, the number of samples and the
first and last sample's offset from startEpochMs. A process's first sample has no rate, so the time from its start
to its first sample is not counted. Standard library only.
"""
import glob
import json
import os
import sys


def main(run_dir):
    summary = json.load(open(os.path.join(run_dir, "summary.json")))
    start, end = summary["startEpochMs"], summary["matchEpochMs"]
    paths = sorted(glob.glob(os.path.join(run_dir, "sample-*.jsonl")))
    if not paths:
        sys.exit(f"cpu_seconds: no sample-*.jsonl in {run_dir}")
    procs = {}
    for path in paths:
        previous = {}
        for line in open(path):
            row = json.loads(line)
            for p in row.get("procs", []):
                key = (row["role"], p["name"], p["pid"])
                last_t, previous[key] = previous.get(key), row["t"]
                if not start <= row["t"] <= end or p["cpu_pct"] is None:
                    continue
                if last_t is None:
                    sys.exit(f"cpu_seconds: {path}: {key} has a rate at {row['t']} but no previous sample")
                acc = procs.setdefault(key, {"cpu_s": 0.0, "n": 0, "first": row["t"]})
                acc["cpu_s"] += p["cpu_pct"] / 100 * (row["t"] - last_t) / 1000
                acc["n"] += 1
                acc["last"] = row["t"]
    print(f"{run_dir}: replay {(end - start) / 1000:.1f} s")
    for (role, name, pid), acc in sorted(procs.items()):
        print(f"  {role:<8} {name:<30} {pid:>8} {acc['cpu_s']:7.1f} CPU-s  n={acc['n']:<4} "
              f"samples {(acc['first'] - start) / 1000:.1f}..{(acc['last'] - start) / 1000:.1f} s")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    for d in sys.argv[1:]:
        main(d)
