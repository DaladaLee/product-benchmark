#!/bin/sh
# Usage: sh profiling/queues/write-conflict-profile.sh
# On the Bench Host. Leases a fresh Copy cluster (2 h), waits until it is ready and runs one Medium B-only run, wc1,
# on the pinned image (copybench/tapstate:1b8c0e08, no patch) with the store profiling write conflicts and every
# operation on the documents SRS append and trim may share (profiling/store-profiler-enable.sh, sent once the run
# has started). After the run it exports the profile (profiling/store-profiler-collect.sh) and pulls the store's
# ~/probe/b_medium_wc1 into the run's result directory, under nodes/store/. Profiled, so not timed. Keeps the lease;
# release it with bench. Progress lines go to $RESULTS_ROOT/write-conflict-queue.log, ending with QUEUE DONE ENV_ID.
# Environment: RESULTS_ROOT (default $HOME/copybench/results).
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
R=${RESULTS_ROOT:-$HOME/copybench/results}
Q=$R/write-conflict-queue.log
log() { echo "$(date -u +%T) $*" >> "$Q"; }
state() { bench list --json | python3 -c 'import json,sys
d=json.load(sys.stdin); l=next((l for l in d["data"]["leases"] if l["id"]==sys.argv[1]),None); print(l and l["state"])' "$ENV_ID"; }
# on ROLE: run the script read from stdin on ROLE's node, dropping the login banner.
on() { { echo 'set -e'; echo 'echo @@BEGIN'; cat; } | bench ssh "$1" --env "$ENV_ID" 2>/dev/null | sed '1,/^@@BEGIN$/d'; }
ENV_ID=$(bench up copy --ttl 2h --json | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["data"]["lease"]["id"] if d.get("ok") else sys.exit("bench up failed"))') \
  || { log "lease FAIL"; exit 1; }
log "leased $ENV_ID ttl=2h"
t=0
until [ "$(state)" = ready ]; do
  sleep 20; t=$((t + 20)); [ "$t" -lt 900 ] || { log "ready FAIL after $t s"; exit 1; }
done
log "ready $ENV_ID after $t s"
L=b_medium_wc1
RES=$R/$ENV_ID---$L
cd "$ROOT"
SIZE=medium sh rig/run-on-cluster.sh "$ENV_ID" - "$L" > "$RES.out" 2>&1 &
P=$!
until grep -q "$L started" "$RES/steps.log" 2>/dev/null; do kill -0 $P 2>/dev/null || break; sleep 5; done
{ echo "set -- ~/probe/$L"; cat "$ROOT/profiling/store-profiler-enable.sh"; } | on store >> "$Q"
log "profiling enable sent"
rc=0; wait $P || rc=$?
log "run end rc=$rc"
{ echo "set -- ~/probe/$L"; cat "$ROOT/profiling/store-profiler-collect.sh"; } | on store >> "$Q"
mkdir -p "$RES/nodes/store"
echo "cd ~ && tar cz probe/$L | base64" | on store | base64 -d | tar xz -C "$RES/nodes/store" \
  && log "profile pulled into $RES/nodes/store/probe/$L"
log "QUEUE DONE $ENV_ID"
