#!/usr/bin/env python3
"""Store counter differences over a run's replay, from a serverstatus-timeline.sh timeline.

Usage: python3 serverstatus_delta.py SS_JSONL SUMMARY_JSON
SS_JSONL is ss-<role>.jsonl from serverstatus-timeline.sh; SUMMARY_JSON is the run's summary.json from
rig/run-copy.sh. Takes the readings nearest the run's startEpochMs and matchEpochMs (server start and the target
holding the backlog) and prints the window, the differences of transactions.totalStarted / totalCommitted /
totalAborted, opcounters.update / delete and wiredTiger.transaction "update conflicts", the ops, mean latency and
busy share (summed latency / window) of opLatencies.writes and .transactions, and aborts, updates and deletes per
20 s window. Standard library only.
"""
import json
import sys

ss, summary = sys.argv[1], json.load(open(sys.argv[2]))
A, B = summary["startEpochMs"], summary["matchEpochMs"]
L = [json.loads(line) for line in open(ss) if line.startswith("{")]


def at(t):
    return min(L, key=lambda x: abs(x["t"] - t))


a, b = at(A), at(B)
secs = (b["t"] - a["t"]) / 1000
if secs <= 0:
    sys.exit(f"serverstatus_delta: {ss} has no readings between startEpochMs {A} and matchEpochMs {B}")


def tx(k):
    return b["transactions"][k] - a["transactions"][k]


print("window", secs, "started", tx("totalStarted"), "committed", tx("totalCommitted"), "aborted", tx("totalAborted"))
print("upd", b["opcounters"]["update"] - a["opcounters"]["update"],
      "del", b["opcounters"]["delete"] - a["opcounters"]["delete"],
      "conflicts", b["wtTransaction"]["update conflicts"] - a["wtTransaction"]["update conflicts"])
for k in ["writes", "transactions"]:
    o = b["opLatencies"][k]["ops"] - a["opLatencies"][k]["ops"]
    lat = b["opLatencies"][k]["latency"] - a["opLatencies"][k]["latency"]
    print(k, o, "avg ms", round(lat / max(o, 1) / 1000, 2), "busy %", round(lat / 1e6 / secs * 100))
for w in range(0, int(secs), 20):
    x, y = at(A + w * 1000), at(A + (w + 20) * 1000)
    print(w, "aborts", y["transactions"]["totalAborted"] - x["transactions"]["totalAborted"],
          "upd", y["opcounters"]["update"] - x["opcounters"]["update"],
          "del", y["opcounters"]["delete"] - x["opcounters"]["delete"])
