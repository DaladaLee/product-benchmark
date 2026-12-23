#!/bin/sh
# run-direct.sh LABEL
# One direct-write run (path A) on the runtime host: load INITIAL docs into the target (untimed, this also
# resets it) -> direct replay of the BACKLOG ops with DIRECT_CONCURRENCY workers and DIRECT_BATCH ops per bulk
# write (timed by copybench) -> verify. Workload, writer shape, durability and endpoints come from
# rig/params.env, shared with the Copy path; override a value with an environment variable.
#   SOURCE_URI=... STORE_URI=... TARGET_URI='mongodb://10.0.0.4:27017/?replicaSet=rs-target' \
#     sh rig/run-direct.sh direct-small-1
# Writes OUT/LABEL/: load.json direct.json verify.json phases.jsonl opcounters.json summary.json and, with
# HOSTS, sample-*.jsonl and sample-summary.txt. Exits non-zero when the target is unreachable, a step
# fails, the sampler dies or verify fails.
# Environment:
#   TARGET_URI, OUT, HOSTS, SSH_OPTS, MONGOSH  see rig/params.env
#   COPYBENCH        copybench command (default: java -jar <this repo>/harness/target/copybench.jar);
#                    add -Xmx for large backlogs
set -eu
[ $# -eq 1 ] || { echo "usage: run-direct.sh LABEL" >&2; exit 2; }
LABEL=$1
HERE=$(cd "$(dirname "$0")" && pwd)
set -a; . "$HERE/params.env"; set +a
URI=$TARGET_URI
JAR=$HERE/../harness/target/copybench.jar
COPYBENCH=${COPYBENCH:-java -jar $JAR}
RUN=$OUT/$LABEL
[ ! -e "$RUN" ] || { echo "run-direct: $RUN already exists" >&2; exit 2; }

echo "run-direct: label=$LABEL variant=$VARIANT out=$RUN"
echo "run-direct: SEED=$SEED INITIAL=$INITIAL BACKLOG=$BACKLOG INSERT_RATIO=$INSERT_RATIO UPDATE_FIELDS=$UPDATE_FIELDS"
echo "run-direct: concurrency=DIRECT_CONCURRENCY=$DIRECT_CONCURRENCY batch=DIRECT_BATCH=$DIRECT_BATCH WRITE_CONCERN=$WRITE_CONCERN JOURNAL=$JOURNAL DB=$DB COLL=$COLL"

# Options identical for load, direct and verify, so all three describe the same trace.
WORKLOAD="--uri $URI --db $DB --coll $COLL --seed $SEED --initial $INITIAL --backlog $BACKLOG
  --insert-ratio $INSERT_RATIO --update-fields $UPDATE_FIELDS --write-concern $WRITE_CONCERN --journal $JOURNAL"

# mongo URI SCRIPT: evaluate SCRIPT (a function body) with mongosh and print its value as one JSON line.
mongo() {
  out=$($MONGOSH --quiet "$1" --eval "print('@@' + EJSON.stringify((() => { $2 })(), {relaxed: true}))") || {
    echo "run-direct: mongosh failed against the target" >&2; return 1; }
  printf '%s\n' "$out" | sed -n 's/^@@//p' | grep . || { echo "run-direct: mongosh printed no result" >&2; return 1; }
}

# Same counter groups as the Copy run (rig/run-copy.sh), so both paths' target-side work can be compared:
# statements (opcounters), commands (metrics.commands) and documents (metrics.document).
COUNTERS='const s = db.adminCommand({serverStatus: 1});
  const c = {};
  for (const n of ["insert", "update", "delete", "bulkWrite", "aggregate", "count", "find"]) {
    const m = s.metrics.commands[n]; c[n] = m ? Number(m.total) : 0;
  }
  const o = {}; for (const k of Object.keys(s.opcounters)) o[k] = Number(s.opcounters[k]);
  const d = {}; for (const k of Object.keys(s.metrics.document)) d[k] = Number(s.metrics.document[k]);
  return {opcounters: o, commands: c, documents: d};'

# Fail fast on a wrong URI: the drivers would otherwise wait 30 s for server selection.
case "${URI#*://}" in *\?*) sep='&' ;; */*) sep='?' ;; *) sep='/?' ;; esac
mongo "${URI}${sep}serverSelectionTimeoutMS=10000" 'return db.adminCommand({ping: 1}).ok;' > /dev/null || {
  echo "run-direct: target not reachable at the given URI; nothing was written to it" >&2; exit 1; }
mkdir -p "$RUN"

SAMPLER=""
STOP=$RUN/sampler.stop
cleanup() {
  [ -n "$SAMPLER" ] || return 0
  touch "$STOP"; kill "$SAMPLER" 2>/dev/null || true; wait "$SAMPLER" 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 1' INT TERM

if [ -n "${HOSTS:-}" ]; then
  sh "$HERE/sample-run.sh" "$RUN" "$STOP" 2> "$RUN/sample-run.log" &
  SAMPLER=$!
  # sample-run.sh logs "sampling" once every role has printed its first line (bounded at 15 s).
  until grep -q '^sample-run: sampling' "$RUN/sample-run.log"; do
    kill -0 "$SAMPLER" 2>/dev/null || { cat "$RUN/sample-run.log" >&2; SAMPLER=""; exit 1; }
    sleep 1
  done
  echo "run-direct: sampler started for: $HOSTS"
else
  echo "run-direct: HOSTS not set, skipping per-second sampling"
fi

# shellcheck disable=SC2086
$COPYBENCH load $WORKLOAD --out "$RUN/load.json"
COUNTERS_BEFORE=$(mongo "$URI" "$COUNTERS")
# shellcheck disable=SC2086
$COPYBENCH direct $WORKLOAD --concurrency "$DIRECT_CONCURRENCY" --batch "$DIRECT_BATCH" --out "$RUN/direct.json"
COUNTERS_AFTER=$(mongo "$URI" "$COUNTERS")

if [ -n "$SAMPLER" ]; then
  touch "$STOP"
  # Non-zero when a sampler died during the run, which leaves the samples incomplete.
  wait "$SAMPLER" || { SAMPLER=""; cat "$RUN/sample-run.log" >&2; exit 1; }
  SAMPLER=""
  rm -f "$STOP"
fi

VERIFY_RC=0
# shellcheck disable=SC2086
$COPYBENCH verify $WORKLOAD --out "$RUN/verify.json" || VERIFY_RC=$?

# Phase bounds are the copybench intervals: the load inserts and the timed direct replay.
python3 - "$RUN" <<'EOF'
import json, sys
run = sys.argv[1]
with open(f"{run}/phases.jsonl", "w") as f:
    for phase in ("load", "direct"):
        r = json.load(open(f"{run}/{phase}.json"))
        f.write(json.dumps({"phase": phase, "start": r["startEpochMs"], "end": r["endEpochMs"]}) + "\n")
EOF

SAMPLE_SUMMARY=""
if [ -n "${HOSTS:-}" ]; then
  python3 "$HERE/sample_summary.py" "$RUN" "$RUN/phases.jsonl" > "$RUN/sample-summary.txt"
  SAMPLE_SUMMARY=sample-summary.txt
fi

if REV=$(git -C "$HERE/../harness" rev-parse --short HEAD 2>/dev/null); then
  DIRTY=$(git -C "$HERE/../harness" status --porcelain -- . | head -n 1)
else
  REV=""; DIRTY=""
fi
JAR_SHA=$(sha256sum "$JAR" | cut -d' ' -f1)

COUNTERS_BEFORE=$COUNTERS_BEFORE COUNTERS_AFTER=$COUNTERS_AFTER REV=$REV DIRTY=$DIRTY JAR_SHA=$JAR_SHA \
  LABEL=$LABEL VERIFY_RC=$VERIFY_RC SAMPLE_SUMMARY=$SAMPLE_SUMMARY python3 - "$RUN" <<'EOF'
import json, os, sys
run, e = sys.argv[1], os.environ
before, after = json.loads(e["COUNTERS_BEFORE"]), json.loads(e["COUNTERS_AFTER"])
delta = {g: {k: after[g][k] - before[g].get(k, 0) for k in after[g]} for g in after}
with open(f"{run}/opcounters.json", "w") as f:
    json.dump({"before": before, "after": after, "delta": delta}, f, indent=2)
direct = json.load(open(f"{run}/direct.json"))
verify = json.load(open(f"{run}/verify.json")) if os.path.exists(f"{run}/verify.json") else None
keys = ("SEED", "INITIAL", "BACKLOG", "INSERT_RATIO", "UPDATE_FIELDS", "SINK_PARALLELISM", "SINK_BATCH",
        "SOURCE_PARALLELISM", "DIRECT_CONCURRENCY", "DIRECT_BATCH", "WRITE_CONCERN", "JOURNAL", "DB", "COLL")
summary = {
    "label": e["LABEL"],
    "path": "direct",
    "variant": e["VARIANT"],
    "params": {k: e[k] for k in keys},
    "harness": {"gitRevision": e["REV"] or None, "gitDirty": bool(e["DIRTY"]) if e["REV"] else None,
                "jarSha256": e["JAR_SHA"]},
    "serverVersion": direct["serverVersion"],
    "traceSha256": direct["traceSha256"],
    "direct": {"ops": direct["ops"]["total"], "requests": direct["requests"], "concurrency": direct["concurrency"],
               "batch": direct["batch"], "elapsedSeconds": direct["elapsedSeconds"],
               "opsPerSecond": direct["opsPerSecond"]},
    "verify": {"passed": e["VERIFY_RC"] == "0" and bool(verify and verify["passed"]), "exitCode": int(e["VERIFY_RC"]),
               "observed": verify and verify["observed"], "expected": verify and verify["expected"]},
    "targetCountersDelta": {"opcounters": {k: delta["opcounters"][k] for k in ("insert", "update", "command")},
                            "commands": delta["commands"], "file": "opcounters.json"},
    "samplerSummary": e["SAMPLE_SUMMARY"] or None,
}
with open(f"{run}/summary.json", "w") as f:
    json.dump(summary, f, indent=2)
    f.write("\n")
EOF

[ "$VERIFY_RC" = 0 ] || { echo "run-direct: verify FAILED (exit $VERIFY_RC), see $RUN/verify.json" >&2; exit 1; }
echo "run-direct: PASS $RUN/summary.json"
