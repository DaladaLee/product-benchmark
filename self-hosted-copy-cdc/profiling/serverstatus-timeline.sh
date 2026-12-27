#!/bin/sh
# Usage: sh profiling/serverstatus-timeline.sh OUT_DIR ROLE MINUTES
# On a DB host (ROLE store or target), started once the run has begun. For MINUTES, reads serverStatus every 500 ms
# inside the mongod container (repl, metrics, locks, network and tcmalloc sections off, so each read is cheap) and
# writes one JSON line per reading to OUT_DIR/ss-ROLE.jsonl: t (epoch ms), opLatencies, transactions, opcounters,
# wtLog (wiredTiger.log) and wtTransaction (wiredTiger.transaction). The store also gets getCmdLineOpts and the
# default read/write concern once, in OUT_DIR/store-config.json. serverstatus_delta.py picks the readings around
# the replay afterwards.
# Environment: MONGOD_CONTAINER (default mongod, as rig/reset-db-node.sh names it).
# Detached: setsid nohup sh profiling/serverstatus-timeline.sh ~/probe/b_medium_r3 store 16 > /dev/null 2>&1 &
set -e
D=${1:?usage: serverstatus-timeline.sh OUT_DIR ROLE MINUTES}
ROLE=${2:?usage: serverstatus-timeline.sh OUT_DIR ROLE MINUTES}
MIN=${3:?usage: serverstatus-timeline.sh OUT_DIR ROLE MINUTES}
NAME=${MONGOD_CONTAINER:-mongod}
mkdir -p "$D"
if [ "$ROLE" = store ]; then
  sudo docker exec "$NAME" mongosh --quiet --eval 'print(EJSON.stringify({cmdLineOpts: db.adminCommand({getCmdLineOpts: 1}), rwConcernDefaults: db.adminCommand({getDefaultRWConcern: 1})}, {relaxed: true}))' > "$D/store-config.json"
fi
sudo docker exec "$NAME" mongosh --quiet --eval "
const end = Date.now() + $MIN * 60000;
while (Date.now() < end) {
  const s = db.adminCommand({serverStatus: 1, repl: 0, metrics: 0, locks: 0, network: 0, tcmalloc: 0});
  print(EJSON.stringify({t: Date.now(), opLatencies: s.opLatencies, transactions: s.transactions, opcounters: s.opcounters,
    wtLog: s.wiredTiger.log, wtTransaction: s.wiredTiger.transaction}, {relaxed: true}));
  sleep(500);
}" > "$D/ss-$ROLE.jsonl" 2> "$D/ss-$ROLE.err"
