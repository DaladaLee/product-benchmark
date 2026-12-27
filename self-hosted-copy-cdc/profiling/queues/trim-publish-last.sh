#!/bin/sh
# Usage: sh profiling/queues/trim-publish-last.sh ENV_ID
# On the Bench Host, after trim-page-ab.sh on the same cluster (waits for its QUEUE DONE). Two Medium B-only runs on
# the diag 5 image with trim publishing its bounds update last: e5 with the default trim page, e6 with a page of
# 100,000. Each run also records the store's serverStatus timeline (profiling/serverstatus-timeline.sh) into
# ~/probe/LABEL on the store node, started once the run has started. Ends with QUEUE2 DONE in the queue log.
# Environment: RESULTS_ROOT (default $HOME/copybench/results); NODE_PROFILING (default ~/profiling), the directory on
#   the store node holding a copy of profiling/ (rig/run-on-cluster.sh does not ship it).
set -e
ENV_ID=${1:?usage: trim-publish-last.sh ENV_ID}
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
R=${RESULTS_ROOT:-$HOME/copybench/results}
Q=$R/$ENV_ID-queue.log
NP=${NODE_PROFILING:-'~/profiling'}
until grep -q "QUEUE DONE" "$Q"; do sleep 15; done
cd "$ROOT"
IMG=copybench/tapstate:1b8c0e08-diag5
for item in "b_medium_e5|-XX:MaxRAMPercentage=65.0 -Dtapstate.diag.srsTrimPublishLast=true" \
            "b_medium_e6|-XX:MaxRAMPercentage=65.0 -Dtapstate.diag.srsTrimPublishLast=true -Dtapstate.diag.srsTrimBatchSize=100000"; do
  L=${item%%|*} O=${item#*|}
  echo "$(date -u +%T) start $L opts=$O" >> "$Q"
  SIZE=medium TAPSTATE_IMAGE=$IMG TAPSTATE_JAVA_OPTS="$O" sh rig/run-on-cluster.sh "$ENV_ID" - "$L" > "$R/$ENV_ID---$L.out" 2>&1 &
  P=$!
  # Start the store's counter timeline after this run's resets.
  until grep -q "$L started" "$R/$ENV_ID---$L/steps.log" 2>/dev/null; do sleep 5; done
  echo "nohup sh $NP/serverstatus-timeline.sh ~/probe/$L store 16 > /dev/null 2>&1 &" | bench ssh store --env "$ENV_ID" > /dev/null 2>&1
  rc=0; wait $P || rc=$?
  echo "$(date -u +%T) end $L rc=$rc" >> "$Q"
done
echo "$(date -u +%T) QUEUE2 DONE" >> "$Q"
