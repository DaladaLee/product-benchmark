#!/bin/sh
# Usage: sh profiling/queues/trim-page-ab.sh ENV_ID
# On the Bench Host, on a ready Copy cluster ENV_ID that stays leased. Four Medium B-only runs one after another on
# the diag 4 image, alternating the default trim page (c1, c2) with a trim page of 100,000 (f2, f3):
# c1 default, f2 page, c2 default, f3 page. Each run's output is $RESULTS_ROOT/ENV_ID---LABEL.out; progress lines
# go to $RESULTS_ROOT/ENV_ID-queue.log, ending with QUEUE DONE (trim-publish-last.sh waits for it).
# Environment: RESULTS_ROOT (default $HOME/copybench/results, as rig/run-on-cluster.sh writes).
set -e
ENV_ID=${1:?usage: trim-page-ab.sh ENV_ID}
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
R=${RESULTS_ROOT:-$HOME/copybench/results}
Q=$R/$ENV_ID-queue.log
IMG=copybench/tapstate:1b8c0e08-diag4
FIX="-XX:MaxRAMPercentage=65.0 -Dtapstate.diag.srsTrimBatchSize=100000"
DEF="-XX:MaxRAMPercentage=65.0"
cd "$ROOT"
for item in "b_medium_c1|$DEF" "b_medium_f2|$FIX" "b_medium_c2|$DEF" "b_medium_f3|$FIX"; do
  L=${item%%|*} O=${item#*|}
  echo "$(date -u +%T) start $L opts=$O" >> "$Q"
  rc=0
  SIZE=medium TAPSTATE_IMAGE=$IMG TAPSTATE_JAVA_OPTS="$O" sh rig/run-on-cluster.sh "$ENV_ID" - "$L" > "$R/$ENV_ID---$L.out" 2>&1 || rc=$?
  echo "$(date -u +%T) end $L rc=$rc" >> "$Q"
done
echo "$(date -u +%T) QUEUE DONE" >> "$Q"
