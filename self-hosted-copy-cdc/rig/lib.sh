# Shared by rig/run-direct.sh and rig/run-copy.sh. Source after rig/pins.env and rig/params.env, with HERE set to rig/.
JAR=$HERE/../harness/target/copybench.jar
COPYBENCH=${COPYBENCH:-java $COPYBENCH_JAVA_OPTS -jar $JAR}

# mongo URI JS-FUNCTION-BODY: evaluate the body with mongosh and print its return value as one relaxed EJSON line.
mongo() {
  out=$($MONGOSH --quiet "$1" --eval "print('@@' + EJSON.stringify((() => { $2 })(), {relaxed: true}))") || {
    echo "${0##*/}: mongosh failed against $1" >&2; return 1; }
  printf '%s\n' "$out" | sed -n 's/^@@//p' | grep . || { echo "${0##*/}: mongosh printed no result" >&2; return 1; }
}

# Target-side write counters, read right before and right after the replay on both paths: statements
# (opcounters), commands (metrics.commands) and documents (metrics.document).
COUNTERS='const s = db.adminCommand({serverStatus: 1});
  const c = {};
  for (const n of ["insert", "update", "delete", "bulkWrite", "aggregate", "count", "find"]) {
    const m = s.metrics.commands[n]; c[n] = m ? Number(m.total) : 0;
  }
  const o = {}; for (const k of Object.keys(s.opcounters)) o[k] = Number(s.opcounters[k]);
  const d = {}; for (const k of Object.keys(s.metrics.document)) d[k] = Number(s.metrics.document[k]);
  return {opcounters: o, commands: c, documents: d};'

# write_phases RUN PHASE...: RUN/phases.jsonl with each PHASE's interval from copybench's RUN/PHASE.json.
write_phases() {
  python3 - "$@" <<'PYEOF'
import json, sys
run = sys.argv[1]
with open(f"{run}/phases.jsonl", "w") as f:
    for phase in sys.argv[2:]:
        r = json.load(open(f"{run}/{phase}.json"))
        f.write(json.dumps({"phase": phase, "start": r["startEpochMs"], "end": r["endEpochMs"]}) + "\n")
PYEOF
}
