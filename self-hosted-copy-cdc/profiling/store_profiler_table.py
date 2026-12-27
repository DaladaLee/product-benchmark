#!/usr/bin/env python3
"""Updates and write conflicts in a run's replay, from a store-profiler-collect.sh export.

Usage: python3 store_profiler_table.py PROFILE_JSONL_GZ SUMMARY_JSON
PROFILE_JSONL_GZ is profile.jsonl.gz from store-profiler-collect.sh; SUMMARY_JSON is the run's summary.json from
rig/run-copy.sh. Counts only entries between its startEpochMs and matchEpochMs (server start to the target holding
the backlog) and prints:
- the number of entries that failed with WriteConflict (errCode 112);
- updates by collection, _id prefix (or resourceType), update shape and outcome (CONFLICT or ok);
- the conflicting updates of srs_chains and workload_claims by resourceType, top-level update keys (or
  replace(root) for a whole-document replace) and the fields of their update operators;
- the append batches: one per committed append bounds update ($max largestSequence) in the replay, its size the
  difference to the previous committed largestSequence, the first one's to the last committed before startEpochMs;
  their count, events, mean size and the share at the largest size.
Standard library only.
"""
import collections
import datetime
import gzip
import json
import sys

WRITE_CONFLICT = 112

summary = json.load(open(sys.argv[2]))
A, B = summary["startEpochMs"], summary["matchEpochMs"]


def ms(d):
    return int(datetime.datetime.fromisoformat(d["ts"]["$date"].replace("Z", "+00:00")).timestamp() * 1000)


def shape(u):
    if isinstance(u, list):
        return "pipeline"
    if not any(k.startswith("$") for k in u):
        return "replace"
    return ",".join(f"{k}:{'/'.join(sorted(v))}" for k, v in u.items() if isinstance(v, dict))


def id_prefix(_id):
    if isinstance(_id, str):
        return _id.split(":")[0]
    if isinstance(_id, dict):
        return str(_id.get("resourceType"))
    return "-"


conflicts = 0
updates = collections.Counter()
shared = collections.Counter()
heads_before, heads = [], []
with gzip.open(sys.argv[1], "rt") as f:
    for line in f:
        d = json.loads(line)
        t, cmd = ms(d), d.get("command", {})
        u, q = cmd.get("u", {}), cmd.get("q", {})
        if (d.get("op") == "update" and "errCode" not in d and isinstance(u, dict)
                and "largestSequence" in u.get("$max", {})):
            if t < A:
                heads_before.append(u["$max"]["largestSequence"])
            elif t <= B:
                heads.append(u["$max"]["largestSequence"])
        if not A <= t <= B:
            continue
        err = d.get("errCode") == WRITE_CONFLICT
        conflicts += err
        if d.get("op") != "update":
            continue
        ns = d["ns"].split(".", 1)[1]
        updates[(ns, id_prefix(q.get("_id")), shape(u)[:70], "CONFLICT" if err else "ok")] += 1
        if err and ns in ("srs_chains", "workload_claims"):
            rt = q["_id"].get("resourceType") if isinstance(q.get("_id"), dict) else ""
            keys = shape(u) if isinstance(u, list) else ("replace(root)" if shape(u) == "replace" else ",".join(u))
            fields = ",".join(k for v in u.values() if isinstance(v, dict) for k in v) if isinstance(u, dict) else ""
            shared[(ns, rt, keys, fields)] += 1

print(f"WriteConflict (errCode {WRITE_CONFLICT}) entries in the replay: {conflicts}")
print("\n# updates: count (collection, _id prefix, shape, outcome)")
for k, v in sorted(updates.items(), key=lambda kv: str(kv[0])):
    print(v, k)
print("\n# conflicting srs_chains / workload_claims updates: count (collection, resourceType, keys, fields)")
for k, v in shared.most_common():
    print(v, k)

if not heads_before or not heads:
    sys.exit("store_profiler_table: no committed append bounds update before or inside the replay")
heads.sort()
sizes = [b - a for a, b in zip([max(heads_before)] + heads, heads)]
full = max(sizes)
print(f"\n# append batches in the replay: {len(sizes)}, events {sum(sizes)}, mean {sum(sizes) / len(sizes):.1f}, "
      f"{100 * sizes.count(full) / len(sizes):.1f}% at the largest size {full}")
