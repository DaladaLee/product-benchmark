#!/bin/sh
# Usage: sh profiling/queues/direct-writer.sh
# On the Bench Host, after split-ab.sh (waits for its QUEUE DONE and takes the cluster id from that line). Three
# Medium A-only runs (the direct writer), d1 d2 d3, on the same cluster. Keeps the lease; release it with bench.
# Progress lines go to the same $RESULTS_ROOT/split-ab-queue.log, ending with A QUEUE DONE ENV_ID.
# Environment: RESULTS_ROOT (default $HOME/copybench/results); HARNESS (default this checkout's
#   self-hosted-copy-cdc), the harness copy to run, which must accept - as the B label.
set -eu
R=${RESULTS_ROOT:-$HOME/copybench/results}
Q=$R/split-ab-queue.log
HARNESS=${HARNESS:-$(cd "$(dirname "$0")/../.." && pwd)}
log() { echo "$(date -u +%T) $*" >> "$Q"; }
until grep -q "QUEUE DONE" "$Q"; do sleep 15; done
ENV_ID=$(grep "QUEUE DONE" "$Q" | tail -n 1 | awk '{print $4}')
cd "$HARNESS"
for i in 1 2 3; do
  L=a_medium_d$i
  log "start $L (direct)"
  rc=0; SIZE=medium sh rig/run-on-cluster.sh "$ENV_ID" "$L" - > "$R/$ENV_ID-$L--.out" 2>&1 || rc=$?
  log "end $L rc=$rc"
done
log "A QUEUE DONE $ENV_ID"
