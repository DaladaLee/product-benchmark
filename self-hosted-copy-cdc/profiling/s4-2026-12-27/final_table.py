"""final_table.py RUN_DIR...: the final stacked campaign's table, one row per run result dir (<env>---LABEL).

B runs (run.sh): step (image tag, plus "+hb1s" when the server ran with a 1 s Hazelcast heartbeat and "+src<N>" when the
source batch was N instead of 1024), the image's commit
(patched commit, or the revision label of a full build),
B seconds (startToMatchSeconds), verify, srsOk, and B split into its startup part (server start -> ready -> resume ->
first SRS append; the first append is the first srs-timeline.jsonl sample whose ring sequences grew) and its replay part
(first SRS append -> target caught up). A runs (path A, rig/run-on-cluster.sh): the direct writer's elapsedSeconds and
its untimed preparation (direct command launch -> timer start: JVM start, trace and plan build, connection warm-up).
Runs with a quiet point (rig/wait-quiet.sh) also show the wait for the database nodes to go quiet before the timer
(the whole wait, first node to confirmation) and whether all three were quiet right before the timer.
Then per step, in the order the steps first appear (give the base step, e.g. main, first): median and min-max of B,
startup and replay, the ratio of the B median to the A median, both with B's startup (B / A) and without it
(replay / A); Copy's share of the direct rate, 100 x median B rate / median A rate, on the replay rate (backlog /
replay) and on the total rate (backlog / B seconds), A's rate being its ops / elapsedSeconds; the change of the median
replay and total rates over the previous step and over the first step, 100 x (rate / earlier rate - 1) in %
(positive = faster); and the median and min-max CPU-seconds of the Tapstate server over the timed phase.
Then one acceptance row per run: the timed total (A: elapsedSeconds; B: startToMatchSeconds), B's startup and replay,
ops/s, the quiet wait, and the run's checks: A needs verify.json passed and direct.json
concurrency 4 x batch 1024; B needs verify PASS, srsOk, no ring advance during the prewrite, the ring advanced by the
backlog, exactly backlog update statements on the target collection (targetWrites.namespace, the top command's count;
the server-wide opcounters also count mongod's own writes such as the 300 s logical session refresh, and runs recorded
before targetWrites.namespace existed show the count as not recorded, outside the verdict), and plan.json holding
exactly the source node src_* with [1, the source batch of summary.json (1024 without it)] and serve.output with
[4, 1024].
Last, per run and process (copybench, the Tapstate server, the source, store and target mongod) over the timed phase
of phases.jsonl (A: direct; B: replay, which runs from the server start to the target caught up and so includes
startup): CPU p50, mean and p95 in vCPUs, CPU-seconds (each sample's rate times the time since that pid's previous
sample), peak RSS and the last VmHWM (the process's lifetime peak) in MiB, and the number of samples, from
sample-<role>.jsonl. A process without samples in the phase is left out (the server during A); on B's runtime,
copybench is the harness's await-writes poller. A process with more than one pid in the phase stops the script.
    python3 -I final_table.py ~/copybench/results/copy-h8---{b_medium_f{n,a,c,e,f}{1,2,3},a_medium_fd{1,2,3}}
"""
import collections, json, math, os, statistics, sys

PROCS = (("runtime", "java:copybench.jar"), ("runtime", "java:tapstate.jar"), ("source", "mongod"), ("store", "mongod"),
         ("target", "mongod"))

def quiet(run, label):
    path = os.path.join(run, label, "quiet.json")
    if not os.path.exists(path): return "-"
    q = json.load(open(path))
    if isinstance(q, list):  # the first version kept only the confirming readings
        return f"≥{max(x['waitMs'] for x in q) / 1000:.1f}{'' if all(x['quiet'] for x in q) else ' NOT quiet'}"
    return f"{q['waitMs'] / 1000:.1f}{'' if all(x['quiet'] for x in q['atTimer']) else ' NOT quiet'}"

def pct(values, p):
    """Nearest-rank percentile, as rig/sample_summary.py."""
    v = sorted(values)
    return v[max(0, math.ceil(p / 100 * len(v)) - 1)]

def resources(run, label, phase, timed):
    """{(role, name): (p50, mean, p95 vCPUs, CPU-seconds, peak RSS MiB, last HWM MiB, samples)} over the phase for each
    process of PROCS with samples in it; the timed process (role, name) must be among them."""
    ph = next(json.loads(l) for l in open(os.path.join(run, label, "phases.jsonl")) if json.loads(l)["phase"] == phase)
    out = {}
    for role, name in PROCS:
        last, inside = {}, collections.defaultdict(list)
        for line in open(os.path.join(run, label, f"sample-{role}.jsonl")):
            x = json.loads(line)
            for p in x.get("procs", []):
                if p["name"] != name: continue
                before, last[p["pid"]] = last.get(p["pid"]), x["t"]
                if not ph["start"] <= x["t"] <= ph["end"] or p["cpu_pct"] is None: continue
                # cpu_pct is the rate since this pid's previous sample.
                if before is None: raise SystemExit(f"{run}: {role} {name} pid {p['pid']} has a rate but no previous sample")
                inside[p["pid"]].append((p, (x["t"] - before) / 1000))
        if len(inside) > 1: raise SystemExit(f"{run}: {role} {name} has pids {sorted(inside)} in phase {phase}")
        for ps in inside.values():
            cpu = [p["cpu_pct"] / 100 for p, _ in ps]
            out[(role, name)] = (pct(cpu, 50), statistics.mean(cpu), pct(cpu, 95), sum(c * dt for c, (_, dt) in zip(cpu, ps)),
                                 max(p["rss_mib"] for p, _ in ps), ps[-1][0]["hwm_mib"], len(ps))
    if timed not in out: raise SystemExit(f"{run}: no {timed[1]} samples in phase {phase}")
    return out

rows, by, a_runs, acc, res = [], collections.defaultdict(list), [], [], []
for run in sys.argv[1:]:
    label = os.path.basename(run.rstrip("/")).split("---")[-1]
    s = json.load(open(os.path.join(run, label, "summary.json")))
    if s.get("path") == "direct":
        a_runs.append((label, s["direct"]["elapsedSeconds"], s["verify"]["passed"], s["direct"].get("preparationSeconds"),
                       quiet(run, label), s["direct"]["ops"] / s["direct"]["elapsedSeconds"]))
        d = json.load(open(os.path.join(run, label, "direct.json")))
        v = json.load(open(os.path.join(run, label, "verify.json")))
        ok = v["passed"] is True and [d["concurrency"], d["batch"]] == [4, 1024]
        res.append((label, "A", resources(run, label, "direct", ("runtime", "java:copybench.jar"))))
        acc.append((label, "A", d["elapsedSeconds"], None, None, d["opsPerSecond"], quiet(run, label),
                    f"{'PASS' if ok else 'FAIL'} (verify {v['passed']}, {d['concurrency']} x {d['batch']})"))
        continue
    srv = json.load(open(os.path.join(run, label, "server.json")))
    A, Z = s["startEpochMs"], s["matchEpochMs"]
    T = [json.loads(l) for l in open(os.path.join(run, label, "srs-timeline.jsonl"))]
    T = [x for x in T if A - 2000 <= x["t"] <= Z + 500]
    cap = lambda x: sum(x["rings"].values())
    first = next(x for x in T if cap(x) > cap(T[0]))["t"]
    sb = s["parallelism"].get("sourceBatch", 1024)
    step = srv["imageTag"].split(":")[-1] + ("+hb1s" if "heartbeat-interval=1s" in (srv.get("javaToolOptions") or "") else "") \
        + ("" if sb == 1024 else f"+src{sb}")
    startup = (first - A) / 1000
    n = s["params"]["backlog"]
    r = resources(run, label, "replay", ("runtime", "java:tapstate.jar"))
    res.append((label, step, r))
    rows.append((label, step, (srv.get("patchedCommit") or srv.get("baseRevision") or "")[:9], s["startToMatchSeconds"], s["verify"], s["srsOk"],
                 s["startToReadyMs"] / 1000, s["readyToResumeMs"] / 1000, (first - s["resumeEpochMs"]) / 1000, startup,
                 (Z - first) / 1000, quiet(run, label), n / ((Z - first) / 1000), n / s["startToMatchSeconds"],
                 r[("runtime", "java:tapstate.jar")][3]))
    by[step].append(rows[-1])
    ev = json.load(open(os.path.join(run, label, "srs-evidence.json")))
    nodes = json.load(open(os.path.join(run, label, "plan.json")))["plan"]["nodes"]
    got = sorted([n["node"].startswith("src_"), n["effective"], n["batch"]["maxRecords"]] for n in nodes)
    plan_ok = got == [[False, 4, 1024], [True, 1, sb]] and any(x["node"] == "serve.output" for x in nodes)
    ns = s["targetWrites"].get("namespace")
    ns_ok = ns is None or ns["update"] == n
    ok = (s["verify"] == "PASS" and s["srsOk"] is True and ev["advancedDuringPrewrite"] == [] and ev["advancedDuringReplay"] == n
          and ns_ok and plan_ok)
    acc.append((label, step, s["startToMatchSeconds"], startup, (Z - first) / 1000, s["opsPerSecond"], quiet(run, label),
                f"{'PASS' if ok else 'FAIL'} (verify {s['verify']}, srsOk {s['srsOk']}, prewrite advance {ev['advancedDuringPrewrite']}, "
                f"replay advance {ev['advancedDuringReplay']}, target collection updates "
                f"{'not recorded' if ns is None else ns['update']} (server-wide {s['targetWrites']['opcounters']['update']}), "
                f"plan {'ok' if plan_ok else 'MISMATCH'} src 1 x {sb})"))

print("| run | step | patched commit | B s | verify | srsOk | start→ready | ready→resume | resume→first append | startup | replay "
      "| quiet wait s |")
print("| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |")
for r in rows:
    print(f"| {r[0]} | {r[1]} | {r[2]} | {r[3]:.1f} | {r[4]} | {r[5]} | {r[6]:.1f} | {r[7]:.1f} | {r[8]:.1f} | {r[9]:.1f} | {r[10]:.1f} "
          f"| {r[11]} |")
print()
if a_runs:
    print("| A run | elapsed s | verify | preparation s | quiet wait s |\n| --- | --- | --- | --- | --- |")
    for a in a_runs:
        print(f"| {a[0]} | {a[1]:.1f} | {a[2]} | {'-' if a[3] is None else f'{a[3]:.1f}'} | {a[4]} |")
    am = statistics.median(a[1] for a in a_runs)
    ar = statistics.median(a[5] for a in a_runs)
    print(f"\nA median {am:.1f} s (min–max {min(a[1] for a in a_runs):.1f}–{max(a[1] for a in a_runs):.1f}), "
          f"rate median {ar:.0f} ops/s\n")
print("| step | n | B median (min–max) | startup median (min–max) | replay median (min–max) | B / A | replay / A "
      "| Copy share, replay rate | Copy share, total rate | replay rate vs previous | total rate vs previous "
      "| replay rate vs first | total rate vs first | server CPU-s median (min–max) |")
print("| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |")
med = statistics.median
prev = first = None
for step, v in by.items():
    b, st, rp, cs = [r[3] for r in v], [r[9] for r in v], [r[10] for r in v], [r[14] for r in v]
    cur = (med(r[12] for r in v), med(r[13] for r in v))  # median replay and total rates
    ratio = (f"{med(b) / am:.2f}", f"{med(rp) / am:.2f}", f"{100 * cur[0] / ar:.1f}%", f"{100 * cur[1] / ar:.1f}%") \
        if a_runs else ("-",) * 4
    change = lambda now, before: f"{100 * (now / before - 1):+.1f}%"
    changes = (change(cur[0], prev[0]), change(cur[1], prev[1]), change(cur[0], first[0]), change(cur[1], first[1])) \
        if prev else ("-",) * 4
    print(f"| {step} | {len(v)} | {med(b):.1f} ({min(b):.1f}–{max(b):.1f}) | {med(st):.1f} ({min(st):.1f}–{max(st):.1f}) | "
          f"{med(rp):.1f} ({min(rp):.1f}–{max(rp):.1f}) | {' | '.join(ratio)} | {' | '.join(changes)} | "
          f"{med(cs):.1f} ({min(cs):.1f}–{max(cs):.1f}) |")
    prev, first = cur, first or cur
print("\n| run | step | total s | startup s | replay s | ops/s | quiet wait s | checks |")
print("| --- | --- | --- | --- | --- | --- | --- | --- |")
for r in acc:
    f = lambda v: "-" if v is None else f"{v:.1f}"
    print(f"| {r[0]} | {r[1]} | {r[2]:.1f} | {f(r[3])} | {f(r[4])} | {r[5]:.0f} | {r[6]} | {r[7]} |")
print("\n| run | step | process | CPU p50 / mean / p95 vCPU | CPU-s | peak RSS MiB | HWM MiB | samples |")
print("| --- | --- | --- | --- | --- | --- | --- | --- |")
for label, step, r in res:
    for (role, name), x in r.items():
        print(f"| {label} | {step} | {role} {name} | {x[0]:.2f} / {x[1]:.2f} / {x[2]:.2f} | {x[3]:.1f} | {x[4]:.0f} | {x[5]:.0f} | {x[6]} |")
