#!/bin/sh
# Usage: sh profiling/store-profiler-collect.sh OUT_DIR
# On the store host, after the B run. Turns the profiler off in every tapstate_cache* database and exports every
# profiled entry (relaxed EJSON, one per line) to OUT_DIR/profile.jsonl.gz, plus serverStatus.transactions to
# OUT_DIR/transactions-end.json. Count the replay's updates and conflicts with store_profiler_table.py.
# Environment: MONGOD_CONTAINER (default mongod).
set -e
D=${1:?usage: store-profiler-collect.sh OUT_DIR}
NAME=${MONGOD_CONTAINER:-mongod}
mkdir -p "$D"
cat > "$D/collect.js" <<'JS'
for (const n of db.adminCommand({listDatabases: 1, nameOnly: true}).databases.map(x => x.name).filter(n => n.startsWith("tapstate_cache"))) {
  const d = db.getSiblingDB(n); d.setProfilingLevel(0);
  d.system.profile.find().forEach(x => print(EJSON.stringify(x, {relaxed: true})));
}
JS
sudo docker cp "$D/collect.js" "$NAME":/tmp/collect.js
sudo docker exec "$NAME" mongosh --quiet /tmp/collect.js > "$D/profile.jsonl" 2> "$D/collect.err"
sudo docker exec "$NAME" mongosh --quiet --eval 'print(EJSON.stringify(db.adminCommand({serverStatus: 1}).transactions, {relaxed: true}))' > "$D/transactions-end.json"
gzip -f "$D/profile.jsonl"
ls -la "$D"
