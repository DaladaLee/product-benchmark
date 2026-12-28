#!/bin/sh
# final.sh ROUNDS: on the Bench Host. The final stacked campaign on the lease in ~/s4/env: each round runs Medium B
# once per step image in stack order (O1, +O2, +O3, +O4, then +O4 with a 1 s Hazelcast heartbeat, which keeps the
# server's default heap setting of tapstate/install.sh because TAPSTATE_JAVA_OPTS replaces it), each with the
# target probed as well (PROBE_TARGET=1), then one direct-writer A run (skipped with A_RUNS=0); every run is fully reset
# by rig/run-on-cluster.sh. STEPS overrides the steps (label-prefix:image[:hb] ...). Stops at the first failed run, or
# when ~/s4/stop exists. FIRST (default 1) is the first round, so later rounds can follow a checked first one.
#   setsid nohup sh final.sh 3 > ~/s4/final.out 2>&1 < /dev/null &
#   A_RUNS=0 STEPS="fn:split-insert-new fa:wip-final-o2 fc:wip-final-o3v2 fe:wip-final-o4v2 ff:wip-final-o4v2:hb" sh final.sh 3
set -u
D=$(cd "$(dirname "$0")" && pwd)
. "$D/lib.sh"
for r in $(seq "${FIRST:-1}" "$1"); do
  for x in ${STEPS:-fn:split-insert-new fa:wip-final-o2 fc:wip-final-o3 fe:wip-final-o4 ff:wip-final-o4:hb}; do
    [ ! -e ~/s4/stop ] || { log "final stopped"; exit 0; }
    L=b_medium_${x%%:*}$r; rest=${x#*:}; IMG=${rest%%:*}
    if [ "$rest" != "$IMG" ]; then
      TAPSTATE_JAVA_OPTS="-XX:MaxRAMPercentage=65.0 -Dtapstate.hz.heartbeat-interval=1s" PROBE_TARGET=1 sh "$D/run.sh" "$L" "$IMG"
    else
      PROBE_TARGET=1 sh "$D/run.sh" "$L" "$IMG"
    fi
    tail -n 30 "$P" | grep -q "end $L rc=0" || { log "final FAIL at $L"; exit 1; }
  done
  [ ! -e ~/s4/stop ] || { log "final stopped"; exit 0; }
  [ "${A_RUNS:-1}" = 1 ] || continue
  L=a_medium_fd$r
  log "start $L (path A)"
  if (cd ~/s4/shc && RESULTS="$HOME/copybench/results/$ENV---$L" SIZE=medium sh rig/run-on-cluster.sh "$ENV" "$L" - \
      > "$HOME/copybench/results/$ENV---$L.out" 2>&1); then log "end $L rc=0"; else log "FAIL $L"; exit 1; fi
done
log "final done"
