#!/usr/bin/env python3
"""Per-stage breakdown of an async-profiler wall-clock profile split by thread.

Usage: python3 wall_stages.py DIR
DIR holds wall-runnable.collapsed and wall-sleeping.collapsed (jfrconv --wall -t --state runnable|sleeping
-o collapsed). Maps every thread to a Copy stage S1-S8 by thread name (and, for Jet threads, by stack) and prints,
per stage, the thread count, runnable and sleeping samples, and the top four stack signatures of each state
(deepest non-JDK frame -> the frame it calls -> leaf) as a share of the stage's samples. Standard library only.
"""
import collections
import re
import sys

JDK = ("java/", "jdk/", "sun/", "javax/")
LINE = re.compile(r"\[(.*?) tid=(\d+)\];(.*) (\d+)$")


def stage(name, stack):
    if name == "tapstate-cdc-mongodb":
        return "S1 tapstate-cdc-mongodb"
    if name.startswith("SimpleConcurrentProcessorImpl-consumer-thread-MongodbV4StreamReader-Processor"):
        return "S2 StreamReader-Processor"
    if name == "MongodbV4StreamReader-Consumer":
        return "S3 StreamReader-Consumer"
    if ".partition-operation.thread-" in name:
        return "S4 hz partition-operation"
    if ".jet.blocking.thread-" in name:
        if re.search(r"SrsSourceProcessor|SrsRingReader|MongoSrsConsumerStore", stack):
            return "S5 jet.blocking (SRS ring reader)"
        if "SinkProcessor" in stack:
            return "S7 jet.blocking (SinkProcessor)"
        return "jet.blocking (other/idle)"
    if ".jet.cooperative.thread-" in name:
        return "S6 jet.cooperative (SinkLaneRouter)" if "SinkLaneRouter" in stack else "jet.cooperative (other/idle)"
    if name.startswith("tapstate-sink-write-"):
        return "S8 tapstate-sink-write"
    for side in ("checkpoint-progress-write", "tapstate-srs-flush-", "tapstate-srs-checkpoints"):
        if name.startswith(side):
            return "side " + side.rstrip("-")
    return None


def short(f):
    return re.sub(r"_\[[a-z0-9]\]$", "", f)


def signature(frames):
    """Deepest non-JDK frame, the JDK frame it calls into, and the leaf."""
    fr = [short(f) for f in frames]
    app = None
    for i in range(len(fr) - 1, -1, -1):
        f = fr[i]
        if ("/" in f or "." in f) and not f.startswith(JDK) and "::" not in f and not f.startswith("/"):
            app = i
            break
    if app is None:
        return " <- ".join(fr[-1:-4:-1])
    parts = [fr[app]]
    if app + 1 < len(fr):
        parts.append(fr[app + 1])
    if fr[-1] not in parts:
        parts.append(fr[-1])
    return " -> ".join(p.replace("/", ".") for p in parts)


def main(d):
    agg = collections.defaultdict(lambda: {"run": 0, "sleep": 0, "threads": set(),
                                           "sig_sleep": collections.Counter(), "sig_run": collections.Counter()})
    for state in ("run", "sleep"):
        path = f"{d}/wall-{'runnable' if state == 'run' else 'sleeping'}.collapsed"
        for line in open(path):
            m = LINE.match(line.rstrip("\n"))
            if not m:
                continue
            name, tid, stack, n = m.group(1), m.group(2), m.group(3), int(m.group(4))
            s = stage(name, stack)
            if not s:
                continue
            a = agg[s]
            a[state] += n
            a["threads"].add(tid)
            a["sig_" + state][signature(stack.split(";"))] += n

    for s in sorted(agg):
        a = agg[s]
        tot = a["run"] + a["sleep"]
        nt = len(a["threads"])
        print(f"\n## {s}: threads={nt} samples={tot} runnable={a['run']} ({100 * a['run'] / tot:.1f}%) "
              f"sleeping={a['sleep']} ({100 * a['sleep'] / tot:.1f}%)")
        for k in ("sig_run", "sig_sleep"):
            for sig, n in a[k].most_common(4):
                print(f"  {k[4:]:5} {100 * n / tot:5.1f}%  {sig[:260]}")


if __name__ == "__main__":
    main(sys.argv[1])
