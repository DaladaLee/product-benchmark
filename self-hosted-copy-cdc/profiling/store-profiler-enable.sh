#!/bin/sh
# Usage: sh profiling/store-profiler-enable.sh OUT_DIR
# On the store host, once the B run has started (after the node resets). Waits up to 10 minutes for Tapstate's
# cache database (tapstate_cache*), then, in each one, recreates system.profile as a 512 MiB capped collection and
# turns the profiler on with a filter that records only:
# - every operation that hit a write conflict (writeConflicts > 0 or errCode 112, WriteConflict);
# - every operation on the documents SRS append and trim may share: srs_log_bounds, workload_claims,
#   srs_cdc_capabilities, srs_chains;
# - trim's event deletes (remove on srs_events).
# Runs detached; the applied status goes to OUT_DIR/enable.out. Export with store-profiler-collect.sh OUT_DIR.
# Environment: MONGOD_CONTAINER (default mongod).
set -e
D=${1:?usage: store-profiler-enable.sh OUT_DIR}
NAME=${MONGOD_CONTAINER:-mongod}
mkdir -p "$D"
cat > "$D/enable.js" <<'JS'
let names = [];
for (let i = 0; i < 600 && names.length === 0; i++) {
  names = db.adminCommand({listDatabases: 1, nameOnly: true}).databases.map(x => x.name).filter(n => n.startsWith("tapstate_cache"));
  if (names.length === 0) sleep(1000);
}
for (const n of names) {
  const d = db.getSiblingDB(n);
  d.setProfilingLevel(0); d.system.profile.drop();
  d.createCollection("system.profile", {capped: true, size: 512 * 1024 * 1024});
  const shared = ["srs_log_bounds", "workload_claims", "srs_cdc_capabilities", "srs_chains"].map(c => n + "." + c);
  const f = {$or: [{writeConflicts: {$gt: 0}}, {errCode: 112}, {ns: {$in: shared}}, {ns: n + ".srs_events", op: "remove"}]};
  print(EJSON.stringify({t: Date.now(), db: n, set: d.setProfilingLevel(1, {filter: f}), now: d.getProfilingStatus()}));
}
if (names.length === 0) print("NO CACHE DB");
JS
sudo docker cp "$D/enable.js" "$NAME":/tmp/enable.js
setsid nohup sh -c "sudo docker exec $NAME mongosh --quiet /tmp/enable.js > '$D/enable.out' 2>&1" > /dev/null 2>&1 < /dev/null &
echo "store profiler enable launched; status in $D/enable.out"
