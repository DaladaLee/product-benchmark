#!/bin/sh
# Usage: STORE_URI=... TARGET_URI=... sh profiling/rate-probe.sh LABEL [SAMPLES]
# On the runtime host during a B run's replay. Every 30 s (plus the time of the queries), SAMPLES times (default 24),
# prints one line:
#   HH:MM:SS read=<SRS read position> bounds={<ring>: <SRS tail sequence>} tgtupd=<target update counter>
# - read: the sum of perTableSeq over the srs_consumer_offsets of every SRS consumer of pipeline copy_LABEL, in
#   every tapstate_cache* database (what replay has read);
# - bounds: largestSequence of each ring in tapstate_cache.srs_log_bounds, keyed by the last 12 characters of its
#   _id (what capture has written);
# - tgtupd: opcounters.update of the target's serverStatus.
# Per window between two lines: captured events/s = delta of bounds / seconds, read events/s = delta of read /
# seconds, read lag = bounds - read.
# Environment: STORE_URI, TARGET_URI (as in rig/params.env); MONGOSH (default: the mongosh image pinned in
#   rig/pins.env, through docker).
set -e
LABEL=${1:?usage: rate-probe.sh LABEL [SAMPLES]}
N=${2:-24}
: "${STORE_URI:?set STORE_URI}" "${TARGET_URI:?set TARGET_URI}"
HERE=$(cd "$(dirname "$0")/../rig" && pwd)
. "$HERE/pins.env"
MONGOSH=${MONGOSH:-docker run --rm --network host $MONGO_IMAGE mongosh}
. "$HERE/lib.sh"
PIPE=copy_$LABEL
SRS_READ="let s = 0;
  for (const x of db.adminCommand({listDatabases: 1, nameOnly: true}).databases) {
    if (!x.name.startsWith('tapstate_cache')) continue;
    const d = db.getSiblingDB(x.name);
    const ids = d.srs_consumers.find({pipelineId: '$PIPE'}, {_id: 1}).toArray().map(c => c._id);
    d.srs_consumer_offsets.find({_id: {\$in: ids}}).forEach(o => o.progress.perTableSeq.forEach(t => s += Number(t.sequence)));
  }
  return s;"
BOUNDS='const r = {}; db.getSiblingDB("tapstate_cache").srs_log_bounds.find().forEach(d => r[d._id.slice(-12)] = Number(d.largestSequence)); return r;'
TGT_UPD='return Number(db.adminCommand({serverStatus: 1}).opcounters.update);'
i=0
while [ $i -lt "$N" ]; do
  echo "$(date -u +%T) read=$(mongo "$STORE_URI" "$SRS_READ" 2>&1) bounds=$(mongo "$STORE_URI" "$BOUNDS" 2>&1) tgtupd=$(mongo "$TARGET_URI" "$TGT_UPD" 2>&1)"
  i=$((i + 1))
  [ $i -eq "$N" ] || sleep 30
done
