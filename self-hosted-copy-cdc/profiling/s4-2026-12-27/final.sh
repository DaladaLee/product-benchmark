#!/bin/sh
# final.sh ROUNDS: on the Bench Host. The final stacked campaign on the lease in ~/s4/env: each round runs Medium B
# once per step image in stack order (O1, +O2, +O3, +O4, then +O4 with a 1 s Hazelcast heartbeat), each with the
# target probed as well (PROBE_TARGET=1), then one direct-writer A run (skipped with A_RUNS=0, run before the B steps
# with A_FIRST=1); every run is fully reset by rig/run-on-cluster.sh. STEPS overrides the steps
# (label-prefix:image[:hb][:o8] ...): hb runs the server with a 1 s Hazelcast heartbeat, keeping the default heap
# setting of tapstate/install.sh because TAPSTATE_JAVA_OPTS replaces it; o8 applies the source template
# tapstate/pipeline/source-batch.tap.yml with a source batch of 8192, which the plan check of rig/run-copy.sh requires.
# Stops at the first failed run, or when ~/s4/stop exists. FIRST (default 1) is the first round, so later rounds can
# follow a checked first one.
#   setsid nohup sh final.sh 3 > ~/s4/final.out 2>&1 < /dev/null &
#   A_RUNS=0 STEPS="fn:split-insert-new fa:wip-final-o2 fc:wip-final-o3v2 fe:wip-final-o4v2 ff:wip-final-o4v2:hb" sh final.sh 3
#   A_FIRST=1 STEPS="fb:2d9555ec fc:9a0e9e78:hb:o8" sh final.sh 1
set -u
D=$(cd "$(dirname "$0")" && pwd)
. "$D/lib.sh"
run_a() {
  L=a_medium_fd$1
  log "start $L (path A)"
  if (cd ~/s4/shc && RESULTS="$HOME/copybench/results/$ENV---$L" SIZE=medium sh rig/run-on-cluster.sh "$ENV" "$L" - \
      > "$HOME/copybench/results/$ENV---$L.out" 2>&1); then log "end $L rc=0"; else log "FAIL $L"; exit 1; fi
}
for r in $(seq "${FIRST:-1}" "$1"); do
  if [ "${A_RUNS:-1}" = 1 ] && [ "${A_FIRST:-0}" = 1 ]; then
    [ ! -e ~/s4/stop ] || { log "final stopped"; exit 0; }
    run_a "$r"
  fi
  for x in ${STEPS:-fn:split-insert-new fa:wip-final-o2 fc:wip-final-o3 fe:wip-final-o4 ff:wip-final-o4:hb}; do
    [ ! -e ~/s4/stop ] || { log "final stopped"; exit 0; }
    L=b_medium_${x%%:*}$r; rest=${x#*:}; IMG=${rest%%:*}; FLAGS=${rest#"$IMG"}:
    case $FLAGS in *:hb:*) OPTS="-XX:MaxRAMPercentage=65.0 -Dtapstate.hz.heartbeat-interval=1s" ;; *) OPTS= ;; esac
    case $FLAGS in *:o8:*) TPL=source-batch.tap.yml SB=8192 ;; *) TPL=source.tap.yml SB=1024 ;; esac
    log "$L template=$TPL sourceBatch=$SB javaOpts=${OPTS:-default}"
    if [ -n "$OPTS" ]; then export TAPSTATE_JAVA_OPTS="$OPTS"; else unset TAPSTATE_JAVA_OPTS; fi
    SOURCE_TEMPLATE=$TPL SOURCE_BATCH=$SB PROBE_TARGET=1 sh "$D/run.sh" "$L" "$IMG"
    tail -n 30 "$P" | grep -q "end $L rc=0" || { log "final FAIL at $L"; exit 1; }
  done
  [ ! -e ~/s4/stop ] || { log "final stopped"; exit 0; }
  if [ "${A_RUNS:-1}" = 1 ] && [ "${A_FIRST:-0}" != 1 ]; then run_a "$r"; fi
done
log "final done"
