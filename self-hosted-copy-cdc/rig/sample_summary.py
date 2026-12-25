#!/usr/bin/env python3
"""Summarize the JSON lines written by sample-host.sh (sample-<role>.jsonl).

Usage: python3 sample_summary.py OUT_DIR [phases.jsonl]

Prints, per role, host CPU and, per process (role, name, pid), CPU p50/p95/max in vCPUs (1.0 = one busy vCPU), max RSS,
final VmHWM and the number of samples; once for the whole run and once per phase when a phases file of
{"phase": name, "start": epoch_ms, "end": epoch_ms} lines is given. Standard library only.
"""
import glob
import json
import math
import os
import sys


def read_jsonl(path):
    with open(path) as f:
        lines = f.read().splitlines()
    rows = []
    for n, line in enumerate(lines, 1):
        try:
            rows.append(json.loads(line))
        except json.JSONDecodeError:
            # A sampler killed mid-write can leave a truncated last line; anything else is corrupt data.
            if n == len(lines):
                print(f"warning: {path}:{n} truncated last line ignored", file=sys.stderr)
                continue
            raise SystemExit(f"{path}:{n}: invalid JSON line")
    return rows


def pct(values, p):
    """Nearest-rank percentile."""
    s = sorted(values)
    return s[max(0, math.ceil(p / 100 * len(s)) - 1)]


def cpu_cols(values):
    """Percent samples (100 = one vCPU) shown as vCPUs."""
    if not values:
        return "     -      -      -"
    return f"{pct(values, 50) / 100:6.2f} {pct(values, 95) / 100:6.2f} {max(values) / 100:6.2f}"


def summarize(title, samples, vcpus):
    print(f"\n== {title}")
    print(f"{'role':<8} {'process':<65} {'pid':>8} {'p50':>6} {'p95':>6} {'max':>6} "
          f"{'maxRSS':>8} {'HWM':>8} {'n':>5}")
    if not samples:
        print("(no samples)")
        return
    for role in sorted({s["role"] for s in samples}):
        rows = [s for s in samples if s["role"] == role]
        n = vcpus.get(role)
        # host_cpu_pct is 100 = the whole machine; scale it to vCPUs like the processes.
        host = [s["host_cpu_pct"] * n for s in rows if s["host_cpu_pct"] is not None] if n else []
        label = f"host (of {n if n else '?'} vCPUs)"
        print(f"{role:<8} {label:<65} {'':>8} {cpu_cols(host)} {'':>8} {'':>8} {len(rows):>5}")
        procs = {}
        for s in rows:
            for p in s["procs"]:
                procs.setdefault((p["name"], p["pid"]), []).append(p)
        for (name, pid), ps in sorted(procs.items()):
            cpu = [p["cpu_pct"] for p in ps if p["cpu_pct"] is not None]
            print(f"{role:<8} {name:<65} {pid:>8} {cpu_cols(cpu)} "
                  f"{max(p['rss_mib'] for p in ps):8.1f} {ps[-1]['hwm_mib']:8.1f} {len(ps):>5}")


def main():
    if len(sys.argv) not in (2, 3):
        raise SystemExit(__doc__)
    paths = sorted(glob.glob(os.path.join(sys.argv[1], "sample-*.jsonl")))
    if not paths:
        raise SystemExit(f"no sample-*.jsonl in {sys.argv[1]}")
    samples, vcpus = [], {}
    for path in paths:
        for row in read_jsonl(path):
            if "vcpus" in row:
                vcpus[row["role"]] = row["vcpus"]
            else:
                samples.append(row)
    print("CPU in vCPUs (1.0 = one fully busy vCPU) for host and processes; RSS/HWM in MiB; HWM = last VmHWM seen (lifetime peak of the process, not per phase)")
    summarize("whole run", samples, vcpus)
    if len(sys.argv) == 3:
        for ph in read_jsonl(sys.argv[2]):
            inside = [s for s in samples if ph["start"] <= s["t"] <= ph["end"]]
            summarize(f"phase {ph['phase']} ({ph['start']}..{ph['end']})", inside, vcpus)


if __name__ == "__main__":
    main()
