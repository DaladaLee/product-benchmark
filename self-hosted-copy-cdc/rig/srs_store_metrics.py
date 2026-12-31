#!/usr/bin/env python3
"""Summarize the server's SRS store metrics from a GET /api/pipelines/<id>/metrics response.

Usage: python3 srs_store_metrics.py AFTER_MS METRICS_JSON

Reads the facts tapstate.pipeline.srs.store.loads and .load.time (counters) and .load.round_trips and .append.duration
(histograms), one point per ring (attribute tapstate.srs.ring). Exit 0 prints, per ring, the load count and time and,
for each histogram, count, sum and p50/p95/p99: the upper bound of the bucket holding that rank, null when it falls
above the last bound. Exit 3 prints {"waiting": reason} while a fact is missing or a point was observed at or before
AFTER_MS (epoch milliseconds), so a caller polls until an observation taken after it. Exit 1 on a response that is
not that shape. Standard library only.
"""
import datetime
import json
import math
import re
import sys

PREFIX = "tapstate.pipeline.srs.store."
COUNTERS = {"loads": PREFIX + "loads", "loadTime": PREFIX + "load.time"}
HISTOGRAMS = {"loadRoundTrips": PREFIX + "load.round_trips", "appendDuration": PREFIX + "append.duration"}
RING = "tapstate.srs.ring"
# java.time.Instant.toString(): 0, 3, 6 or 9 fraction digits, always UTC.
INSTANT = re.compile(r"^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(?:\.(\d{1,9}))?Z$")


def epoch_ms(text):
    m = INSTANT.match(text)
    if not m:
        sys.exit(f"srs_store_metrics: unreadable instant {text!r}")
    whole = datetime.datetime.strptime(m.group(1), "%Y-%m-%dT%H:%M:%S").replace(tzinfo=datetime.timezone.utc)
    return whole.timestamp() * 1000 + int((m.group(2) or "0").ljust(9, "0")) / 1e6


def rank_bound(point, quantile):
    count, bounds, buckets = point["count"], point["bounds"], point["bucketCounts"]
    if len(buckets) != len(bounds) + 1 or sum(buckets) != count:
        sys.exit(f"srs_store_metrics: inconsistent histogram point {point}")
    if count == 0:
        return None
    rank, seen = max(1, math.ceil(quantile * count)), 0
    for i, n in enumerate(buckets):
        seen += n
        if seen >= rank:
            return bounds[i] if i < len(bounds) else None


def main():
    if len(sys.argv) != 3:
        sys.exit("usage: srs_store_metrics.py AFTER_MS METRICS_JSON")
    after = int(sys.argv[1])
    facts = {f["name"]: f for f in json.load(open(sys.argv[2]))["facts"]}
    missing = [n for n in [*COUNTERS.values(), *HISTOGRAMS.values()] if n not in facts or not facts[n]["points"]]
    if missing:
        print(json.dumps({"waiting": f"no points for {missing}"}))
        sys.exit(3)
    stale = [f"{n} at {p['observedAt']}" for n in [*COUNTERS.values(), *HISTOGRAMS.values()]
             for p in facts[n]["points"] if epoch_ms(p["observedAt"]) <= after]
    if stale:
        print(json.dumps({"waiting": f"observed at or before {after}: {stale}"}))
        sys.exit(3)
    rings = {}
    for key, name in COUNTERS.items():
        for p in facts[name]["points"]:
            rings.setdefault(p["attributes"][RING], {})[key] = {"value": p["value"], "unit": facts[name]["unit"]}
    for key, name in HISTOGRAMS.items():
        for p in facts[name]["points"]:
            rings.setdefault(p["attributes"][RING], {})[key] = {
                "count": p["count"], "sum": p["sum"], "unit": facts[name]["unit"],
                **{f"p{round(q * 100)}": rank_bound(p, q) for q in (0.50, 0.95, 0.99)}}
    observed = max((p["observedAt"] for n in [*COUNTERS.values(), *HISTOGRAMS.values()] for p in facts[n]["points"]),
                   key=epoch_ms)
    print(json.dumps({"observedAt": observed, "rings": rings}))


if __name__ == "__main__":
    main()
