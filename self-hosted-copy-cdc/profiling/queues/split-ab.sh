#!/bin/sh
# Usage: sh profiling/queues/split-ab.sh
# On the Bench Host. Leases a fresh Copy cluster (3 h) and waits until it is ready; loads the pinned server image on
# the runtime node and builds the split-bounds image there (profiling/patch-image-module.sh: the
# adapter-mongo-store module of SPLIT_COMMIT, sent from TAPSTATE_SRC); then Medium B-only runs alternating the
# unmodified and the split image, k1 s1 k2 s2 k3 s3, and one split run, wc2, with the store profiling write conflicts
# (profiling/store-profiler-enable.sh and store-profiler-collect.sh), whose ~/probe/b_medium_wc2 is pulled into its
# result directory under nodes/store/. Keeps the lease (direct-writer.sh runs next on it); release it with bench.
# Progress lines go to $RESULTS_ROOT/split-ab-queue.log, ending with QUEUE DONE ENV_ID.
# Environment: TAPSTATE_SRC (default $HOME/copybench/tapstate), a tapstate checkout that contains SPLIT_COMMIT
#   (fork branch srs-bounds-split-1b8c0e08); ARTIFACTS (default $HOME/copybench/artifacts, holding the image tarball
#   named in rig/pins.env); RESULTS_ROOT (default $HOME/copybench/results).
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
. "$ROOT/rig/pins.env"
R=${RESULTS_ROOT:-$HOME/copybench/results}
Q=$R/split-ab-queue.log
ARTIFACTS=${ARTIFACTS:-$HOME/copybench/artifacts}
TAPSTATE_SRC=${TAPSTATE_SRC:-$HOME/copybench/tapstate}
SPLIT_COMMIT=1b14f236cb82a1d21026ddd8f9a0ce9b03f54a91
MODULE=adapters/adapter-mongo-store
BASE=copybench/tapstate:1b8c0e08 SPLIT=copybench/tapstate:1b8c0e08-split
log() { echo "$(date -u +%T) $*" >> "$Q"; }
state() { bench list --json | python3 -c 'import json,sys
d=json.load(sys.stdin); l=next((l for l in d["data"]["leases"] if l["id"]==sys.argv[1]),None); print(l and l["state"])' "$ENV_ID"; }
# on ROLE: run the script read from stdin on ROLE's node, dropping the login banner.
on() { { echo 'set -e'; echo 'echo @@BEGIN'; cat; } | bench ssh "$1" --env "$ENV_ID" 2>/dev/null | sed '1,/^@@BEGIN$/d'; }
git -C "$TAPSTATE_SRC" cat-file -e "$SPLIT_COMMIT^{commit}" || { echo "split-ab: $TAPSTATE_SRC lacks $SPLIT_COMMIT" >&2; exit 1; }
ENV_ID=$(bench up copy --ttl 3h --json | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["data"]["lease"]["id"] if d.get("ok") else sys.exit("bench up failed"))') \
  || { log "lease FAIL"; exit 1; }
log "leased $ENV_ID ttl=3h"
t=0
until [ "$(state)" = ready ]; do
  sleep 20; t=$((t + 20)); [ "$t" -lt 900 ] || { log "ready FAIL after $t s"; exit 1; }
done
log "ready $ENV_ID after $t s"
{ echo "base64 -d <<'IMGEOF' | gunzip | docker load > /dev/null"; base64 "$ARTIFACTS/$TAPSTATE_TARBALL"; echo IMGEOF; } | on runtime >> "$Q"
log "base image loaded"
{ echo 'rm -rf ~/split-src && mkdir -p ~/split-src'
  echo "base64 -d <<'SRCEOF' | tar xz -C ~/split-src"
  git -C "$TAPSTATE_SRC" archive --format=tar.gz "$SPLIT_COMMIT" "$MODULE/src/main/java" | base64
  echo SRCEOF
  echo 'SRC_DIR=~/split-src'
  echo "set -- $BASE $SPLIT $SPLIT_COMMIT $MODULE"
  cat "$ROOT/profiling/patch-image-module.sh"
} | on runtime >> "$Q" 2>&1
on runtime <<X | grep -q 1b8c0e08 || { log "build FAIL: no split image"; exit 1; }
docker image inspect -f '{{index .Config.Labels "org.opencontainers.image.revision"}}' $SPLIT
X
log "split image built"
cd "$ROOT"
run() { # LABEL IMAGE [profile]
  L=$1 RES=$R/$ENV_ID---$1
  log "start $L image=$2"
  TAPSTATE_IMAGE=$2 SIZE=medium sh rig/run-on-cluster.sh "$ENV_ID" - "$L" > "$RES.out" 2>&1 &
  P=$!
  if [ "${3:-}" = profile ]; then
    until grep -q "$L started" "$RES/steps.log" 2>/dev/null; do kill -0 $P 2>/dev/null || break; sleep 5; done
    { echo "set -- ~/probe/$L"; cat "$ROOT/profiling/store-profiler-enable.sh"; } | on store >> "$Q"
  fi
  rc=0; wait $P || rc=$?
  log "end $L rc=$rc"
  if [ "${3:-}" = profile ]; then
    { echo "set -- ~/probe/$L"; cat "$ROOT/profiling/store-profiler-collect.sh"; } | on store >> "$Q"
    mkdir -p "$RES/nodes/store"
    echo "cd ~ && tar cz probe/$L | base64" | on store | base64 -d | tar xz -C "$RES/nodes/store" && log "profile pulled for $L"
  fi
}
for i in 1 2 3; do run b_medium_k$i $BASE; run b_medium_s$i $SPLIT; done
run b_medium_wc2 $SPLIT profile
log "QUEUE DONE $ENV_ID"
