#!/usr/bin/env python3
"""Render benchmark run directories into the results table.

Usage: python3 rig/fill_results.py --size small --out-dir DIR RUN_DIR...

Reads the files run-direct.sh / run-copy.sh write into OUT/<label>/, prints Markdown and writes it to
DIR/<size>/README.md. Offline: only reads JSON. Malformed JSON aborts.

Path: a run with summary.path == "direct" is "A direct"; any other run is "B Copy".
Clean state: reset-*.json files in the run dir holding the last JSON line of reset-db-node.sh or, after a
reinstall, reset-runtime.sh (all "ok": true).
A run is valid when verify passed and clean state is verified; invalid runs are listed with the reason.
B rows split the timed seconds into start->ready, ready->resume and resume->last write and, from srs-timeline.jsonl,
give when every SRS ring and when the target first reached the backlog size, all relative to the server start.
"""
import argparse
import glob
import json
import os
import statistics
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from sample_summary import pct, read_jsonl  # noqa: E402

DIRECT, COPY = "A direct", "B Copy"
PATHS = (DIRECT, COPY)
# B's timed seconds, split at the server ready and the resume call (summary.json, milliseconds).
PARTS = {"startToReadyMs": "start→ready", "readyToResumeMs": "ready→resume", "resumeToMatchMs": "resume→last write"}


def load(path):
    try:
        with open(path) as f:
            return json.load(f)
    except json.JSONDecodeError as e:
        raise SystemExit(f"malformed JSON: {path}: {e}")


def load_opt(run, name):
    path = os.path.join(run, name)
    return load(path) if os.path.exists(path) else None


def clean_state(run):
    resets = [load(p) for p in sorted(glob.glob(os.path.join(run, "reset-*.json")))]
    if not resets:
        return None
    return all(r.get("ok") is True for r in resets)


def cpu(run, phase):
    """Per process CPU p50/p95 in vCPUs (1.00 = one fully busy vCPU) and peak RSS MiB over the timed phase."""
    paths = sorted(glob.glob(os.path.join(run, "sample-*.jsonl")))
    phases = os.path.join(run, "phases.jsonl")
    if not paths or not os.path.exists(phases):
        return None
    bounds = next((p for p in read_jsonl(phases) if p["phase"] == phase), None)
    if bounds is None:
        raise SystemExit(f"{phases}: no phase {phase}")
    procs = {}
    for path in paths:
        for s in read_jsonl(path):
            if "vcpus" in s or not bounds["start"] <= s["t"] <= bounds["end"]:
                continue
            for p in s["procs"]:
                procs.setdefault(f"{s['role']}/{p['name'].split()[0]}", []).append(p)
    cells = []
    for name, ps in sorted(procs.items()):
        c = [p["cpu_pct"] for p in ps if p["cpu_pct"] is not None]
        cpu_s = f"{pct(c, 50) / 100:.2f}/{pct(c, 95) / 100:.2f}" if c else "-"
        cells.append(f"{name} {cpu_s} ({max(p['rss_mib'] for p in ps):.0f} MiB)")
    return "<br>".join(cells)


def timeline(run, s):
    """Seconds from server start to the first poll where every ring had appended BACKLOG sequences (counted from
    the first poll, which precedes the server start; a pipeline with its own capture has a second ring holding the
    same changes, so the rings are not summed) and where the target had BACKLOG update statements; None when the run has no timeline, "not reached" when a threshold was never met."""
    path = os.path.join(run, "srs-timeline.jsonl")
    if not os.path.exists(path):
        return None
    lines = read_jsonl(path)
    if not lines:
        raise SystemExit(f"{path}: empty")
    backlog, start, base = s["params"]["backlog"], s["startEpochMs"], lines[0]["rings"]
    if not base:
        raise SystemExit(f"{path}: first poll holds no SRS ring")

    def first(cond):
        t = next((x["t"] for x in lines if cond(x)), None)
        return "not reached" if t is None else (t - start) / 1000

    def appended(x):
        if x["rings"].keys() != base.keys():
            raise SystemExit(f"{path}: ring set changed at t={x['t']}: {sorted(x['rings'])} vs {sorted(base)}")
        return min(x["rings"][k] - base[k] for k in base)

    return {"rings": first(lambda x: appended(x) >= backlog), "target": first(lambda x: x["targetUpdates"] >= backlog)}


def parse(run):
    s = load(os.path.join(run, "summary.json"))
    reset = clean_state(run)
    if s.get("path") == "direct":
        d = s["direct"]
        tw = s["targetCountersDelta"]
        writes = {"insertCmds": tw["commands"]["insert"], "updateStmts": tw["opcounters"]["update"],
                  "updateCmds": tw["commands"]["update"]}
        row = {"path": DIRECT, "seconds": d["elapsedSeconds"], "ops": d["opsPerSecond"],
               "verify": s["verify"]["passed"], "srs": "n/a", "parallelism": "n/a", "phase": "direct",
               "parts": None, "timeline": None}
    else:
        tw = s.get("targetWrites") or load_opt(run, "target-writes.json")
        writes = tw and {"insertCmds": tw["commands"]["insert"], "updateStmts": tw["opcounters"]["update"],
                         "updateCmds": tw["commands"]["update"]}
        ev = load_opt(run, "srs-evidence.json")
        if ev is None:
            srs = "missing"
        else:
            adv = ev["advancedDuringPrewrite"]
            srs = ("yes" if ev["ok"] else "no") + (f", ring advanced during prewrite: {', '.join(adv)}" if adv else "")
        par = (s.get("parallelism") or {}).get("status", "missing")
        row = {"path": COPY, "seconds": s["startToMatchSeconds"], "ops": s["opsPerSecond"],
               "verify": s["verify"] == "PASS", "srs": srs, "parallelism": par, "phase": "replay",
               "parts": {k: s[k] / 1000 for k in PARTS}, "timeline": timeline(run, s)}
    if writes:
        cmds = writes["updateCmds"]
        writes["perCmd"] = f"{writes['updateStmts'] / cmds:.0f}" if cmds else "-"
    reasons = [r for r, bad in (("verify failed", not row["verify"]),
                                ("clean-state verification missing", reset is None),
                                ("clean-state verification failed", reset is False)) if bad]
    row.update(label=s["label"], writes=writes, cpu=cpu(run, row["phase"]), reset=reset, reasons=reasons)
    return row


def spread(values, fmt):
    return f"{fmt.format(statistics.median(values))} ({fmt.format(min(values))}–{fmt.format(max(values))})"


def render(size, rows):
    out = [f"# Results: {size}", "", "## Runs", "",
           "| Path | Label | Seconds | " + " | ".join(f"B {v} s" for v in PARTS.values())
           + " | B rings at backlog s | B target at backlog s | Ops/s | Verify | Insert cmds | Update stmts "
           "| Update cmds | Stmts/cmd | SRS verified | Parallelism | CPU p50/p95 in vCPUs (peak RSS), timed phase "
           "| Clean state |",
           "|" + " --- |" * 18]
    sec = lambda v: f"{v:.3f}" if isinstance(v, float) else v  # noqa: E731
    for r in rows:
        w = r["writes"] or {}
        cs = {None: "no", True: "yes", False: "failed"}[r["reset"]]
        parts = " | ".join(f"{r['parts'][k]:.3f}" if r["parts"] else "n/a" for k in PARTS)
        tl = r["timeline"]
        tl = (f"{sec(tl['rings'])} | {sec(tl['target'])}" if tl
              else "n/a | n/a" if r["path"] == DIRECT else "no timeline | no timeline")
        out.append(f"| {r['path']} | {r['label']} | {r['seconds']:.3f} | {parts} | {tl} | {r['ops']:.1f} | "
                   f"{'pass' if r['verify'] else 'FAIL'} | {w.get('insertCmds', 'missing')} | "
                   f"{w.get('updateStmts', 'missing')} | {w.get('updateCmds', 'missing')} | {w.get('perCmd', 'missing')} | "
                   f"{r['srs']} | {r['parallelism']} | {r['cpu'] or 'no samples'} | {cs} |")
    valid = {p: [r for r in rows if r["path"] == p and not r["reasons"]] for p in PATHS}
    direct_ops = statistics.median([r["ops"] for r in valid[DIRECT]]) if valid[DIRECT] else None
    out += ["", "## Summary (valid runs: verify pass and clean state verified)", "",
            "| Metric | " + " | ".join(PATHS) + " |", "| --- | --- | --- |"]
    cell = lambda p, k, fmt: spread([r[k] for r in valid[p]], fmt) if valid[p] else "n/a"  # noqa: E731
    out.append("| Valid runs | " + " | ".join(str(len(valid[p])) for p in PATHS) + " |")
    out.append("| Seconds, median (min–max) | " + " | ".join(cell(p, "seconds", "{:.3f}") for p in PATHS) + " |")
    for k, name in PARTS.items():
        out.append(f"| B {name} seconds, median (min–max) | n/a | "
                   + (spread([r["parts"][k] for r in valid[COPY]], "{:.3f}") if valid[COPY] else "n/a") + " |")
    out.append("| Ops/s, median (min–max) | " + " | ".join(cell(p, "ops", "{:.1f}") for p in PATHS) + " |")
    share = (f"{100 * statistics.median([r['ops'] for r in valid[COPY]]) / direct_ops:.1f}"
             if direct_ops and valid[COPY] else "n/a")
    out.append(f"| Copy share of direct, % | | {share} |")
    invalid = [r for r in rows if r["reasons"]]
    if invalid:
        out += ["", "## Excluded runs", ""] + [f"- {r['path']} `{r['label']}`: {'; '.join(r['reasons'])}" for r in invalid]
    return "\n".join(out) + "\n"


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--size", required=True, choices=("small", "medium", "large"))
    ap.add_argument("--out-dir", required=True, help="writes OUT_DIR/<size>/README.md")
    ap.add_argument("runs", nargs="+")
    a = ap.parse_args()
    md = render(a.size, [parse(r) for r in a.runs])
    print(md, end="")
    dest = os.path.join(a.out_dir, a.size)
    os.makedirs(dest, exist_ok=True)
    with open(os.path.join(dest, "README.md"), "w") as f:
        f.write(md)


if __name__ == "__main__":
    main()
