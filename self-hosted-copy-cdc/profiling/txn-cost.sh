#!/bin/sh
# Usage: STORE_URI=... sh profiling/txn-cost.sh
# Against an idle store, the cost of one SRS-append-like transaction per write method. Each transaction
# (readConcern majority, writeConcern majority with j: true) writes 690 new documents of a 1,900-byte field with
# ordered bulk writes, then a $max on one bounds document, and commits. Methods, 40 transactions each:
# pipelineUpsert (updateOne upserts with [{$replaceWith: {$literal: doc}}], the SRS append's form),
# replaceUpsert (replaceOne upserts) and insert (insertMany); pipelineUpsert and insert run twice.
# Prints, per round, the median and p90 ms per transaction and the events/s at the median.
# Creates and finally drops the database copybench_micro on the store.
# Environment: STORE_URI; MONGOSH (default: the mongosh image pinned in rig/pins.env, through docker).
set -e
: "${STORE_URI:?set STORE_URI}"
HERE=$(cd "$(dirname "$0")/../rig" && pwd)
. "$HERE/pins.env"
MONGOSH=${MONGOSH:-docker run --rm --network host $MONGO_IMAGE mongosh}
$MONGOSH --quiet "$STORE_URI" --eval '
const N = 690, B = 40, pad = "x".repeat(1900);
const dbn = "copybench_micro"; db.getSiblingDB(dbn).dropDatabase();
const s = db.getMongo().startSession(); const c = s.getDatabase(dbn).ev;
db.getSiblingDB(dbn).createCollection("ev");
let seq = 0;
function batch(kind) {
  const docs = [];
  for (let i = 0; i < N; i++) { const id = {ring: "r", seq: seq++}; docs.push({_id: id, op: "i", p: pad}); }
  const t = Date.now();
  s.startTransaction({readConcern: {level: "majority"}, writeConcern: {w: "majority", j: true}});
  if (kind === "pipelineUpsert") c.bulkWrite(docs.map(d => ({updateOne: {filter: {_id: d._id}, update: [{$replaceWith: {$literal: d}}], upsert: true}})), {ordered: true});
  else if (kind === "replaceUpsert") c.bulkWrite(docs.map(d => ({replaceOne: {filter: {_id: d._id}, replacement: d, upsert: true}})), {ordered: true});
  else c.insertMany(docs, {ordered: true});
  s.getDatabase(dbn).bounds.updateOne({_id: "b"}, {$max: {largest: seq}}, {upsert: true});
  s.commitTransaction();
  return Date.now() - t;
}
for (const k of ["pipelineUpsert", "insert", "replaceUpsert", "pipelineUpsert", "insert"]) {
  const ts = []; for (let i = 0; i < B; i++) ts.push(batch(k)); ts.sort((a, b) => a - b);
  print(k.padEnd(15) + " ms/batch median " + ts[B >> 1] + " p90 " + ts[Math.floor(B * 0.9)] + "  -> " + (N * 1000 / ts[B >> 1]).toFixed(0) + " events/s");
}
db.getSiblingDB(dbn).dropDatabase(); print("dropped");'
