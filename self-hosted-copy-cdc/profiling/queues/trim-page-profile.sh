#!/bin/sh
# Usage: AP=<async-profiler dir on the runtime node> sh profiling/queues/trim-page-profile.sh ENV_ID
# On the Bench Host, after trim-publish-last.sh on the same cluster (waits for its QUEUE2 DONE). One profiled
# Medium B-only run, p1, on the diag 4 image with a trim page of 100,000: a wall-clock async-profiler profile
# (profiling/asprof-replay.sh) on the runtime node and the store's serverStatus timeline on the store node, both
# into ~/probe/b_medium_p1 there. Profiled, so not timed. Ends with QUEUE3 DONE in the queue log.
# Environment: AP (required, an unpacked async-profiler 4.x on the runtime node); RESULTS_ROOT (default
#   $HOME/copybench/results); NODE_PROFILING (default ~/profiling), the directory on the runtime and store nodes
#   holding a copy of profiling/ (rig/run-on-cluster.sh does not ship it).
set -e
ENV_ID=${1:?usage: trim-page-profile.sh ENV_ID}
AP=${AP:?set AP to the async-profiler directory on the runtime node}
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
R=${RESULTS_ROOT:-$HOME/copybench/results}
Q=$R/$ENV_ID-queue.log
NP=${NODE_PROFILING:-'~/profiling'}
until grep -q "QUEUE2 DONE" "$Q"; do sleep 15; done
cd "$ROOT"
L=b_medium_p1
echo "$(date -u +%T) start $L (profiled, fix config)" >> "$Q"
SIZE=medium TAPSTATE_IMAGE=copybench/tapstate:1b8c0e08-diag4 TAPSTATE_JAVA_OPTS="-XX:MaxRAMPercentage=65.0 -Dtapstate.diag.srsTrimBatchSize=100000" \
  sh rig/run-on-cluster.sh "$ENV_ID" - $L > "$R/$ENV_ID---$L.out" 2>&1 &
P=$!
until grep -q "$L started" "$R/$ENV_ID---$L/steps.log" 2>/dev/null; do sleep 5; done
echo "mkdir -p ~/probe; AP=$AP nohup sh $NP/asprof-replay.sh $L wall > ~/probe/prof-$L.out 2>&1 &" | bench ssh runtime --env "$ENV_ID" > /dev/null 2>&1
echo "nohup sh $NP/serverstatus-timeline.sh ~/probe/$L store 16 > /dev/null 2>&1 &" | bench ssh store --env "$ENV_ID" > /dev/null 2>&1
rc=0; wait $P || rc=$?
echo "$(date -u +%T) end $L rc=$rc" >> "$Q"
echo "$(date -u +%T) QUEUE3 DONE" >> "$Q"
