#!/usr/bin/env python3
"""Where the SRS append (stage S4) spends its store-write time, from a wall-clock profile sampled every 20 ms.

Usage: python3 store_write_time.py DIR
DIR holds wall.collapsed (jfrconv --wall -t -o collapsed). Takes the samples of the Hazelcast partition-operation
threads whose stack is inside MongoSrsLogStore, and prints their total in seconds, then the 18 heaviest
(deepest io.tapstate frame | deepest MongoDB driver operation, [wait] when the stack ends in a socket read,
else [cpu]) with their share and seconds. Standard library only.
"""
import collections
import re
import sys

INTERVAL_S = 0.02
DRIVER_OP = re.compile(r"com/mongodb/(client/internal|internal/operation)/[A-Za-z]+\."
                       r"(insert|update|commit|bulk|execute|find|withTransaction|startTransaction|abort|replace|count"
                       r"|aggregate)")

c = collections.Counter()
tot = 0
for line in open(f"{sys.argv[1]}/wall.collapsed"):
    stack, _, n = line.rstrip().rpartition(" ")
    fr = stack.split(";")
    if "partition-operation" not in fr[0] or "MongoSrsLogStore" not in stack:
        continue
    n = int(n)
    tot += n
    ts = [f for f in fr if f.startswith("io/tapstate")]
    ops = [f for f in fr if DRIVER_OP.search(f)]
    key = (ts[-1].split("/")[-1][:70] if ts else "-") + " | " + (ops[-1].split("/")[-1][:60] if ops else "-")
    leaf = ";".join(fr[-15:])
    wait = "SocketStream.read" in leaf or "Net.poll" in leaf
    c[key + (" [wait]" if wait else " [cpu]")] += n
print(f"store write total {tot * INTERVAL_S:.1f} s")
for k, v in c.most_common(18):
    print(f"{100 * v / tot:5.1f}% {v * INTERVAL_S:6.1f}s {k}")
