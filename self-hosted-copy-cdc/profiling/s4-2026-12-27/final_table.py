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
Then per step, in the order the steps first appear: median and min-max of B, startup and replay, the ratio of the
B median to the A median, both with B's startup (B / A) and without it (replay / A), and the gain of the B and replay
medians over the previous step and over the first step, as the time reduction in % (positive = faster).
Last, one acceptance row per run: the timed total (A: elapsedSeconds; B: startToMatchSeconds), B's startup and replay,
ops/s, the CPU (mean and p95, in vCPUs) and peak RSS of the timed process over the timed phase (A: copybench direct;
B: the Tapstate server), the quiet wait, and the run's checks: A needs verify.json passed and direct.json
concurrency 4 x batch 1024; B needs verify PASS, srsOk, no ring advance during the prewrite, the ring advanced by the
backlog, exactly backlog update statements on the target collection (targetWrites.namespace, the top command's count;
the server-wide opcounters also count mongod's own writes such as the 300 s logical session refresh, and runs recorded
before targetWrites.namespace existed show the count as not recorded, outside the verdict), and plan.json holding
exactly the source node src_* with [1, the source batch of summary.json (1024 without it)] and serve.output with
[4, 1024].
    python3 -I final_table.py ~/copybench/results/copy-h8---{b_medium_f{n,a,c,e,f}{1,2,3},a_medium_fd{1,2,3}}
"""
import collections, json, os, statistics, sys

def quiet(run, label):
    path = os.path.join(run, label, "quiet.json")
    if not os.path.exists(path): return "-"
    q = json.load(open(path))
    if isinstance(q, list):  # the first version kept only the confirming readings
        return f"≥{max(x['waitMs'] for x in q) / 1000:.1f}{'' if all(x['quiet'] for x in q) else ' NOT quiet'}"
    return f"{q['waitMs'] / 1000:.1f}{'' if all(x['quiet'] for x in q['atTimer']) else ' NOT quiet'}"

def timed_proc(run, label, name, phase):
    """Mean and p95 CPU (vCPUs) and peak RSS (MiB) of the runtime process `name` over the run's phase `phase`."""
    ph = next(json.loads(l) for l in open(os.path.join(run, label, "phases.jsonl")) if json.loads(l)["phase"] == phase)
    ps = [p for l in open(os.path.join(run, label, "sample-runtime.jsonl")) for x in [json.loads(l)] if "procs" in x
          and ph["start"] <= x["t"] <= ph["end"] for p in x["procs"] if p["name"] == name]
    if not ps: raise SystemExit(f"{run}: no {name} samples in phase {phase}")
    cpu = sorted(p["cpu_pct"] / 100 for p in ps if p["cpu_pct"] is not None)
    return f"{statistics.mean(cpu):.2f} / {cpu[max(0, -(-95 * len(cpu) // 100) - 1)]:.2f}", f"{max(p['rss_mib'] for p in ps):.0f}"

rows, by, a_runs, acc = [], collections.defaultdict(list), [], []
for run in sys.argv[1:]:
    label = os.path.basename(run.rstrip("/")).split("---")[-1]
    s = json.load(open(os.path.join(run, label, "summary.json")))
    if s.get("path") == "direct":
        a_runs.append((label, s["direct"]["elapsedSeconds"], s["verify"]["passed"], s["direct"].get("preparationSeconds"),
                       quiet(run, label)))
        d = json.load(open(os.path.join(run, label, "direct.json")))
        v = json.load(open(os.path.join(run, label, "verify.json")))
        ok = v["passed"] is True and [d["concurrency"], d["batch"]] == [4, 1024]
        acc.append((label, "A", d["elapsedSeconds"], None, None, d["opsPerSecond"],
                    *timed_proc(run, label, "java:copybench.jar", "direct"), quiet(run, label),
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
    rows.append((label, step, (srv.get("patchedCommit") or srv.get("baseRevision") or "")[:9], s["startToMatchSeconds"], s["verify"], s["srsOk"],
                 s["startToReadyMs"] / 1000, s["readyToResumeMs"] / 1000, (first - s["resumeEpochMs"]) / 1000, startup,
                 (Z - first) / 1000, quiet(run, label)))
    by[step].append(rows[-1])
    ev = json.load(open(os.path.join(run, label, "srs-evidence.json")))
    nodes = json.load(open(os.path.join(run, label, "plan.json")))["plan"]["nodes"]
    got = sorted([n["node"].startswith("src_"), n["effective"], n["batch"]["maxRecords"]] for n in nodes)
    plan_ok = got == [[False, 4, 1024], [True, 1, sb]] and any(n["node"] == "serve.output" for n in nodes)
    n = s["params"]["backlog"]
    ns = s["targetWrites"].get("namespace")
    ns_ok = ns is None or ns["update"] == n
    ok = (s["verify"] == "PASS" and s["srsOk"] is True and ev["advancedDuringPrewrite"] == [] and ev["advancedDuringReplay"] == n
          and ns_ok and plan_ok)
    acc.append((label, step, s["startToMatchSeconds"], startup, (Z - first) / 1000, s["opsPerSecond"],
                *timed_proc(run, label, "java:tapstate.jar", "replay"), quiet(run, label),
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
    print(f"\nA median {am:.1f} s (min–max {min(a[1] for a in a_runs):.1f}–{max(a[1] for a in a_runs):.1f})\n")
print("| step | n | B median (min–max) | startup median (min–max) | replay median (min–max) | B / A | replay / A "
      "| B gain vs previous | replay gain vs previous | B gain vs first | replay gain vs first |")
print("| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |")
med = statistics.median
prev = first = None
for step, v in by.items():
    b, st, rp = [r[3] for r in v], [r[9] for r in v], [r[10] for r in v]
    ratio = (f"{med(b) / am:.2f}", f"{med(rp) / am:.2f}") if a_runs else ("-", "-")
    gain = lambda now, before: f"{(before - now) / before:+.1%} ({before - now:+.1f} s)"
    cur = (med(b), med(rp))
    gains = (gain(cur[0], prev[0]), gain(cur[1], prev[1]), gain(cur[0], first[0]), gain(cur[1], first[1])) if prev \
        else ("-",) * 4
    print(f"| {step} | {len(v)} | {med(b):.1f} ({min(b):.1f}–{max(b):.1f}) | {med(st):.1f} ({min(st):.1f}–{max(st):.1f}) | "
          f"{med(rp):.1f} ({min(rp):.1f}–{max(rp):.1f}) | {ratio[0]} | {ratio[1]} | {' | '.join(gains)} |")
    prev, first = cur, first or cur
print("\n| run | step | total s | startup s | replay s | ops/s | CPU mean / p95 vCPU | peak RSS MiB | quiet wait s | checks |")
print("| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |")
for r in acc:
    f = lambda v: "-" if v is None else f"{v:.1f}"
    print(f"| {r[0]} | {r[1]} | {r[2]:.1f} | {f(r[3])} | {f(r[4])} | {r[5]:.0f} | {r[6]} | {r[7]} | {r[8]} | {r[9]} |")
