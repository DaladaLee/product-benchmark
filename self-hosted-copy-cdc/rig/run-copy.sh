#!/bin/sh
# Usage: rig/run-copy.sh LABEL        (LABEL: [a-z0-9_], new for every run)
# One Copy CDC run against a running Tapstate server. All parameters come from rig/params.env.
# The pipeline is copy_LABEL, the source db src_LABEL and the target db tgt_LABEL, so reruns need no reinstall.
# Steps: load source -> connections + Copy pipeline (srs: true) -> start -> target count == INITIAL
#   -> stop retaining state -> prewrite BACKLOG -> resume (timer starts) -> verify --wait (timer stops).
# Evidence: per-second samples (with HOSTS), the store's SRS ring bounds at stop / before resume / after verify,
# the target mongod's write counters around the replay, the resolved plan parallelism and, with PROFILE=1, a
# profile of the target db.
# Writes OUT/LABEL/{summary.json,srs-evidence.json,plan.json,target-writes.json,verify.json,phases.jsonl,...};
# exits 1 when verify, the SRS check (no SRS ring in the store) or the parallelism assertion fails.
# Environment: SOURCE_URI, STORE_URI, TARGET_URI, TAPSTATE_API, TAPSTATE_CREDS, OUT, MONGOSH, HOSTS, SSH_OPTS
#   (see rig/params.env); COPYBENCH (default: java -jar <this repo>/harness/target/copybench.jar); PROFILE=1.
set -eu
LABEL=${1:?usage: run-copy.sh LABEL}
case $LABEL in *[!a-z0-9_]*) echo "run-copy: LABEL must match [a-z0-9_]+" >&2; exit 2 ;; esac
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/params.env"
JAR=$HERE/../harness/target/copybench.jar
COPYBENCH=${COPYBENCH:-java -jar $JAR}
PROFILE=${PROFILE:-0}
PIPE=copy_$LABEL SRC_ID=src_$LABEL TGT_ID=tgt_$LABEL SRC_DB=src_$LABEL TGT_DB=tgt_$LABEL
RUN=$OUT/$LABEL
[ ! -e "$RUN" ] || { echo "run-copy: $RUN already exists" >&2; exit 2; }
mkdir -p "$RUN"
WORKLOAD="--seed $SEED --initial $INITIAL --backlog $BACKLOG --insert-ratio $INSERT_RATIO --update-fields $UPDATE_FIELDS"
WORKLOAD="$WORKLOAD --write-concern $WRITE_CONCERN --journal $JOURNAL"

with_db() { # URI DB: put DB into a mongodb://host:port/?opts URI
  case $1 in */\?*) printf '%s' "$1" | sed "s#/?#/$2?#" ;; *) echo "run-copy: URI must look like mongodb://h:p/?opts: $1" >&2; exit 2 ;; esac
}
SRC_URI=$(with_db "$SOURCE_URI" "$SRC_DB")
TGT_URI=$(with_db "$TARGET_URI" "$TGT_DB")

copybench() { # COMMAND URI DB OUTFILE [EXTRA...]
  c=$1 u=$2 d=$3 o=$4; shift 4
  # shellcheck disable=SC2086
  $COPYBENCH "$c" --uri "$u" --db "$d" --coll "$COLL" $WORKLOAD --out "$RUN/$o" "$@"
}
mongo() { # URI JS-FUNCTION-BODY -> relaxed EJSON of its return value, one line
  out=$($MONGOSH --quiet "$1" --eval "print('@@' + EJSON.stringify((() => { $2 })(), {relaxed: true}))") || {
    echo "run-copy: mongosh failed against $1" >&2; return 1; }
  printf '%s\n' "$out" | sed -n 's/^@@//p' | grep . || { echo "run-copy: mongosh printed no result" >&2; return 1; }
}
api() { # METHOD PATH [BODY]
  if [ $# -eq 3 ]; then
    curl -sSf -X "$1" -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' --data-binary "$3" "$TAPSTATE_API$2"
  else
    curl -sSf -X "$1" -H "Authorization: Bearer $TOKEN" "$TAPSTATE_API$2"
  fi
}
wait_for() { # DESCRIPTION SHELL-CONDITION
  i=0
  until eval "$2"; do
    i=$((i + 1)); [ "$i" -le "$TIMEOUT_S" ] || { echo "run-copy: timed out waiting for $1" >&2; exit 1; }
    sleep 1
  done
}
now_ms() { date +%s%3N; }
target_count() { mongo "$TARGET_URI" "return db.getSiblingDB('$TGT_DB').$COLL.countDocuments({});"; }
# largestSequence of every SRS ring in the store's cache database(s); ring ids are srs-log-bounds:srs.<chain>.<table>.
SRS_BOUNDS='const r = {};
  for (const x of db.adminCommand({listDatabases: 1, nameOnly: true}).databases) {
    if (!x.name.startsWith("tapstate_cache")) continue;
    db.getSiblingDB(x.name).srs_log_bounds.find({_id: /^srs-log-bounds:srs\./}).forEach(d => r[x.name + "/" + d._id] = Number(d.largestSequence));
  }
  return r;'
srs_bounds() { mongo "$STORE_URI" "$SRS_BOUNDS"; }

SAMPLER=""
STOP=$RUN/sampler.stop
cleanup() {
  [ -n "$SAMPLER" ] || return 0
  touch "$STOP"; kill "$SAMPLER" 2>/dev/null || true; wait "$SAMPLER" 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 1' INT TERM

TOKEN=$(curl -sSf -H 'Content-Type: application/json' --data-binary @"$TAPSTATE_CREDS" "$TAPSTATE_API/auth/login" \
  | sed -n 's/.*"token" *: *"\([^"]*\)".*/\1/p')
[ -n "$TOKEN" ] || { echo "run-copy: login returned no token" >&2; exit 1; }

echo "== load $INITIAL docs into $SRC_DB"
copybench load "$SRC_URI" "$SRC_DB" load.json
mongo "$SOURCE_URI" "return db.getSiblingDB('$SRC_DB').runCommand({collMod: '$COLL', changeStreamPreAndPostImages: {enabled: true}}).ok;"

echo "== connections + pipeline $PIPE"
NL='\n'
SRC_YML="version: tapstate/v1${NL}kind: source${NL}id: $SRC_ID${NL}connector: mongodb${NL}mode: cdc${NL}tables: [$COLL]${NL}config: {uri: '$SRC_URI', preImage: true}${NL}"
TGT_YML="version: tapstate/v1${NL}kind: source${NL}id: $TGT_ID${NL}connector: mongodb${NL}config: {uri: '$TGT_URI&w=$WRITE_CONCERN&journal=$JOURNAL'}${NL}"
PIPE_YML="version: tapstate/v1${NL}kind: pipeline${NL}id: $PIPE${NL}source: { id: $SRC_ID, srs: true, nodeConfig: { preImage: true } }${NL}settings: {read_mode: snapshot_and_cdc}${NL}serve:${NL}  from: /.*/${NL}  sync:${NL}    - {id: output, source: $TGT_ID, write_mode: upsert, on_full_load: clear}${NL}"
api POST /api/artifacts:apply "{\"drafts\":[{\"source\":\"source.tap.yml\",\"content\":\"$SRC_YML\"},{\"source\":\"target.tap.yml\",\"content\":\"$TGT_YML\"}]}"; echo
api POST /api/connections:discover-schema "{\"id\":\"$SRC_ID\",\"connectorId\":\"mongodb\",\"settings\":{\"uri\":\"$SRC_URI\",\"preImage\":true}}" > /dev/null
api POST /api/artifacts:apply "{\"drafts\":[{\"source\":\"source.tap.yml\",\"content\":\"$SRC_YML\"},{\"source\":\"target.tap.yml\",\"content\":\"$TGT_YML\"},{\"source\":\"pipeline.tap.yml\",\"content\":\"$PIPE_YML\"}]}"; echo
api GET "/api/pipelines/$PIPE" | grep -q '"srs":true' || { echo "run-copy: pipeline $PIPE lacks srs: true" >&2; exit 1; }

echo "== snapshot"
api POST "/api/pipelines/$PIPE:start" > /dev/null
wait_for "target count $INITIAL" '[ "$(target_count)" = "$INITIAL" ]'

# Parallelism assertion, before the timer: GET /api/pipelines/<id>/status carries plan.nodes[] with each node's
# effective parallelism and batch.maxRecords (PipelineObservationApiTest at 1b8c0e08). The run's plan is fixed
# by the same pipeline config the resume runs on. Sink nodes are named serve.<...>; the other node is the source.
# TODO: the node naming is taken from the test fixture ("serve.s"); confirm against a real plan.json.
api GET "/api/pipelines/$PIPE/status" > "$RUN/plan.json"
PARALLELISM=$(python3 - "$RUN/plan.json" "$SINK_PARALLELISM" "$SINK_BATCH" "$SOURCE_PARALLELISM" <<'EOF'
import json, sys
plan = json.load(open(sys.argv[1])).get("plan")
sp, sb, src = (int(v) for v in sys.argv[2:5])
if not plan or not plan.get("nodes"):
    print("unverified"); sys.exit(0)
bad = []
for n in plan["nodes"]:
    eff, batch = n.get("effective"), (n.get("batch") or {}).get("maxRecords")
    if n["node"].startswith("serve."):
        if eff != sp or batch != sb: bad.append(f"{n['node']}: effective={eff} batch={batch}, want {sp}/{sb}")
    elif eff != src: bad.append(f"{n['node']}: effective={eff}, want {src}")
if bad: print("mismatch: " + "; ".join(bad), file=sys.stderr); print("mismatch"); sys.exit(0)
print("verified")
EOF
)
echo "run-copy: parallelism $PARALLELISM (see $RUN/plan.json)"
[ "$PARALLELISM" != mismatch ] || exit 1

echo "== stop retaining state, prewrite $BACKLOG ops"
api POST "/api/pipelines/$PIPE:stop" '{"purgeState":false}' > /dev/null
wait_for "pipeline STOPPED" 'api GET "/api/pipelines/$PIPE/status" | grep -q "\"state\":\"STOPPED\""'
SRS_AT_STOP=$(srs_bounds)
copybench prewrite "$SRC_URI" "$SRC_DB" prewrite.json

if [ -n "$HOSTS" ]; then
  HOSTS=$HOSTS SSH_OPTS=$SSH_OPTS sh "$HERE/sample-run.sh" "$RUN" "$STOP" 2> "$RUN/sample-run.log" &
  SAMPLER=$!
  # sample-run.sh logs "sampling" once every role has printed its first line (bounded at 15 s).
  until grep -q '^sample-run: sampling' "$RUN/sample-run.log"; do
    kill -0 "$SAMPLER" 2>/dev/null || { cat "$RUN/sample-run.log" >&2; SAMPLER=""; exit 1; }
    sleep 1
  done
  echo "run-copy: sampler started for: $HOSTS"
else
  echo "run-copy: HOSTS not set, skipping per-second sampling"
fi

# Target-side evidence: statements (opcounters), commands and documents; PROFILE=1 also profiles the target db.
COUNTERS='const s = db.adminCommand({serverStatus: 1}); const c = {};
  for (const n of ["insert", "update", "delete", "bulkWrite"]) { const m = s.metrics.commands[n]; c[n] = m ? Number(m.total) : 0; }
  const o = {}; for (const k of Object.keys(s.opcounters)) o[k] = Number(s.opcounters[k]);
  const d = {}; for (const k of Object.keys(s.metrics.document)) d[k] = Number(s.metrics.document[k]);
  return {opcounters: o, commands: c, documents: d};'
BEFORE=$(mongo "$TARGET_URI" "$COUNTERS")
[ "$PROFILE" != 1 ] || mongo "$TARGET_URI" "const d = db.getSiblingDB('$TGT_DB'); d.setProfilingLevel(0); d.system.profile.drop();
  d.createCollection('system.profile', {capped: true, size: 1024 * 1024 * 1024}); return d.setProfilingLevel(2).ok;" > /dev/null

SRS_BEFORE_RESUME=$(srs_bounds)

echo "== resume"
RESUME_MS=$(now_ms)
api POST "/api/pipelines/$PIPE:start" > /dev/null
RC=0
copybench verify "$TGT_URI" "$TGT_DB" verify.json --wait --timeout-s "$TIMEOUT_S" --poll-ms "$POLL_MS" || RC=$?
MATCH_MS=$(now_ms)
SRS_AFTER_VERIFY=$(srs_bounds)

if [ -n "$SAMPLER" ]; then
  touch "$STOP"
  # Non-zero when a sampler died during the run, which leaves the samples incomplete.
  wait "$SAMPLER" || { SAMPLER=""; cat "$RUN/sample-run.log" >&2; exit 1; }
  SAMPLER=""
  rm -f "$STOP"
fi

mongo "$TARGET_URI" "const b = $BEFORE; const a = (() => { $COUNTERS })(); const delta = {};
  for (const g of Object.keys(a)) { delta[g] = {}; for (const k of Object.keys(a[g])) delta[g][k] = a[g][k] - (b[g][k] || 0); }
  delta.opsPerUpdateCommand = delta.commands.update ? delta.opcounters.update / delta.commands.update : null;
  return delta;" > "$RUN/target-writes.json"
[ "$PROFILE" != 1 ] || mongo "$TARGET_URI" "const d = db.getSiblingDB('$TGT_DB'); d.setProfilingLevel(0); const p = d.system.profile;
  const byOp = {}; p.aggregate([{\$group: {_id: '\$op', n: {\$sum: 1}}}]).forEach(x => byOp[x._id] = x.n);
  const u = {setDoc: 0, otherOperatorDoc: 0, replacement: 0, pipeline: 0, upsertTrue: 0, upsertFalse: 0};
  p.find({op: 'update'}).forEach(x => { const c = x.command || {}; const v = c.u;
    if (Array.isArray(v)) u.pipeline++;
    else if (v && Object.keys(v).length && Object.keys(v).every(k => k[0] === '\$')) { if ('\$set' in v) u.setDoc++; else u.otherOperatorDoc++; }
    else u.replacement++;
    if (c.upsert) u.upsertTrue++; else u.upsertFalse++; });
  const examples = [];
  for (const op of ['update', 'insert', 'delete']) { const x = p.findOne({op: op}); if (x && examples.length < 3) examples.push(EJSON.stringify({op: x.op, command: x.command}).slice(0, 400)); }
  return {byOp: byOp, updates: u, examples: examples};" > "$RUN/target-profile.json"

# A ring that advanced between stop and resume took prewrite ops into SRS while the pipeline was stopped; it is
# recorded (ringAdvancedDuringPrewrite), not failed: at 1b8c0e08 the pipeline-shared mcp ring keeps capturing
# after stop. The check fails only when the store holds no SRS ring at all.
SRS_AT_STOP=$SRS_AT_STOP SRS_BEFORE_RESUME=$SRS_BEFORE_RESUME SRS_AFTER_VERIFY=$SRS_AFTER_VERIFY python3 - "$RUN" <<'EOF'
import json, os, sys
e = os.environ
stop, before, after = (json.loads(e[k]) for k in ("SRS_AT_STOP", "SRS_BEFORE_RESUME", "SRS_AFTER_VERIFY"))
advanced = sorted(k for k in before if before[k] != stop.get(k))
json.dump({"atStop": stop, "beforeResume": before, "afterVerify": after, "rings": len(after),
           "advancedDuringPrewrite": advanced, "ringAdvancedDuringPrewrite": bool(advanced), "ok": bool(after)},
          open(f"{sys.argv[1]}/srs-evidence.json", "w"), indent=2)
EOF

# Phase bounds: the load, the untimed prewrite and the timed replay (resume -> verify match).
python3 - "$RUN" "$RESUME_MS" "$MATCH_MS" <<'EOF'
import json, sys
run = sys.argv[1]
with open(f"{run}/phases.jsonl", "w") as f:
    for phase in ("load", "prewrite"):
        r = json.load(open(f"{run}/{phase}.json"))
        f.write(json.dumps({"phase": phase, "start": r["startEpochMs"], "end": r["endEpochMs"]}) + "\n")
    f.write(json.dumps({"phase": "replay", "start": int(sys.argv[2]), "end": int(sys.argv[3])}) + "\n")
EOF
SAMPLE_SUMMARY=null
if [ -n "$HOSTS" ]; then
  python3 "$HERE/sample_summary.py" "$RUN" "$RUN/phases.jsonl" > "$RUN/sample-summary.txt"
  SAMPLE_SUMMARY='"sample-summary.txt"'
fi
SRS_OK=$(python3 -c 'import json,sys; print(str(json.load(open(sys.argv[1]))["ok"]).lower())' "$RUN/srs-evidence.json")

SECONDS_X=$(awk -v a="$RESUME_MS" -v b="$MATCH_MS" 'BEGIN { printf "%.3f", (b - a) / 1000 }')
OPS=$(awk -v n="$BACKLOG" -v s="$SECONDS_X" 'BEGIN { printf "%.1f", n / s }')
VERIFY=$([ "$RC" = 0 ] && echo PASS || echo FAIL)
cat > "$RUN/summary.json" <<EOF
{"label": "$LABEL", "pipeline": "$PIPE", "sourceDb": "$SRC_DB", "targetDb": "$TGT_DB",
 "params": {"seed": $SEED, "initial": $INITIAL, "backlog": $BACKLOG, "insertRatio": $INSERT_RATIO,
   "updateFields": "$UPDATE_FIELDS", "writeConcern": "$WRITE_CONCERN", "journal": $JOURNAL},
 "resumeEpochMs": $RESUME_MS, "matchEpochMs": $MATCH_MS, "resumeToMatchSeconds": $SECONDS_X, "opsPerSecond": $OPS,
 "verify": "$VERIFY", "srsOk": $SRS_OK, "srsEvidence": "srs-evidence.json",
 "parallelism": {"status": "$PARALLELISM", "sink": $SINK_PARALLELISM, "sinkBatch": $SINK_BATCH, "source": $SOURCE_PARALLELISM},
 "samplerSummary": $SAMPLE_SUMMARY, "targetWrites": $(cat "$RUN/target-writes.json")}
EOF
cat "$RUN/summary.json"
[ "$VERIFY" = PASS ] || exit 1
[ "$SRS_OK" = true ] || { echo "run-copy: SRS evidence failed, see $RUN/srs-evidence.json" >&2; exit 1; }
