#!/usr/bin/env python3
"""Summarize and check the V4 profiling image's probe lines from the server's saved stdout.

Usage: python3 -I c2156_probe_lines.py SUMMARY SRS_LINES
  SUMMARY    the profiled run's summary.json: startEpochMs (the timed server's start) and the product's
             srsStore.total.readAhead.exactReads
  SRS_LINES  every "SRS_<KIND> atMs=..." line of the server container's docker logs, saved after the run
The probe lines are cumulative per JVM, printed every 5 s while they change, so the last line at or after startEpochMs
of each kind (and of each kind / dropped / since) holds the timed JVM's totals. Prints JSON:
  linesBeforeTimer     SRS_ lines stamped before startEpochMs: the JVM stopped for the prewrite printed them, so a
                       count above 0 shows docker logs kept its output across the stop
  loadCommandsByKind   per kind (readAhead, exact): loads, transactions, started.<cmd> and failed.<cmd> counts, and
                       perTransaction (each started count / transactions)
  readAheadProbe       the SRS_READ_AHEAD_PROBE fields, plus hitRoundTripsPerHit, hitMeanNs and writeCheckMeanNs
  appendByRead         per "dropped=<..> since=<..>": count, meanMs and p50Le/p95Le/p99Le (bucket upper bounds in s)
Exits 1 when the run cannot answer one of the V4 profiling metrics (load commands by read kind, read-ahead hits
and their round trips, write checks, held bytes, append time by read): an unreadable line, no line before
startEpochMs, no line at or after it of one of the three probe kinds, no readAhead kind, an exact kind present without
the product's exact reads or missing with them, or a probe or append line without a field those metrics are read from.
Standard library only.
"""
import json
import sys

PROBE_KINDS = ("SRS_LOAD_COMMANDS_KIND", "SRS_READ_AHEAD_PROBE", "SRS_APPEND_BY_READ")
PROBE_FIELDS = ("hits", "hitRoundTrips", "hitsWithRoundTrips", "hitNanos", "writeChecks", "writeCheckNanos",
                "peakHeldBytes")
APPEND_FIELDS = ("count", "sumNanos", "p50Le", "p95Le", "p99Le")


def parse(line):
    kind, *pairs = line.split(" ")
    if not kind.startswith("SRS_") or not pairs or not pairs[0].startswith("atMs=") or not all("=" in p for p in pairs):
        sys.exit(f"c2156_probe_lines: unreadable line {line[:200]!r}")
    fields = dict(p.split("=", 1) for p in pairs)
    return kind, int(fields.pop("atMs")), fields


def main():
    if len(sys.argv) != 3:
        sys.exit("usage: c2156_probe_lines.py SUMMARY SRS_LINES")
    with open(sys.argv[1]) as f:
        summary = json.load(f)
    start = summary["startEpochMs"]
    exact_reads = summary["srsStore"]["total"]["readAhead"]["exactReads"]
    before, by_kind, probe, appends = 0, {}, None, {}
    for line in open(sys.argv[2]).read().splitlines():
        kind, at, f = parse(line)
        if at < start:
            before += 1
        elif kind == "SRS_LOAD_COMMANDS_KIND":
            k = f.pop("kind")
            by_kind[k] = {n: int(v) for n, v in f.items()}
        elif kind == "SRS_READ_AHEAD_PROBE":
            probe = {k: int(v) for k, v in f.items()}
        elif kind == "SRS_APPEND_BY_READ":
            appends[f"dropped={f['dropped']} since={f['since']}"] = f
    if before == 0:
        sys.exit(f"c2156_probe_lines: no line before {start}, so docker logs did not keep the stopped JVM's output")
    missing = [k for k, v in zip(PROBE_KINDS, (by_kind, probe, appends)) if not v]
    if missing:
        sys.exit(f"c2156_probe_lines: no {missing} line at or after {start}")
    if "readAhead" not in by_kind:
        sys.exit("c2156_probe_lines: no SRS_LOAD_COMMANDS_KIND kind=readAhead line")
    # SrsLoadCommands prints a kind only once a read of that kind happened, so an exact line is missing exactly when
    # the product counted no record read on its own.
    if ("exact" in by_kind) != (exact_reads > 0):
        sys.exit(f"c2156_probe_lines: kind=exact line {'present' if 'exact' in by_kind else 'missing'} with "
                 f"{exact_reads} exact reads in the store metrics")
    absent = [k for k in PROBE_FIELDS if k not in probe]
    absent += [f"{key} {k}" for key, f in appends.items() for k in APPEND_FIELDS if k not in f]
    if absent:
        sys.exit(f"c2156_probe_lines: probe lines without {absent}")
    for v in by_kind.values():
        v["perTransaction"] = {k[len("started."):]: round(n / v["transactions"], 3) if v["transactions"] else None
                               for k, n in v.items() if k.startswith("started.")}
    hits = probe["hits"]
    probe["hitRoundTripsPerHit"] = probe["hitRoundTrips"] / hits if hits else None
    probe["hitMeanNs"] = probe["hitNanos"] / hits if hits else None
    probe["writeCheckMeanNs"] = probe["writeCheckNanos"] / probe["writeChecks"] if probe["writeChecks"] else None
    append = {}
    for key, f in appends.items():
        count = int(f["count"])
        append[key] = {"count": count, "meanMs": int(f["sumNanos"]) / count / 1e6 if count else None,
                       **{q: f[q + "Le"] for q in ("p50", "p95", "p99")}}
    print(json.dumps({"linesBeforeTimer": before, "loadCommandsByKind": by_kind, "readAheadProbe": probe,
                      "appendByRead": append}))


if __name__ == "__main__":
    main()
