#!/bin/sh
# Usage: AP=<async-profiler dir> sh profiling/asprof-replay.sh LABEL wall|cpu
# On the runtime host, started next to a B run (rig/run-copy.sh LABEL, launched by rig/run-on-cluster.sh).
# Profiles the Tapstate server with async-profiler over the run's replay, per thread, into OUT_DIR:
# - copies AP into the server container while the server is stopped for the prewrite;
# - attaches when the server starts again (wall: -e wall -i 20ms; cpu: -e cpu, else itimer, -i 10ms) and
#   snapshots /proc/<jvm>/task/*/{comm,stat} into start.tsv;
# - wall only: three thread dumps 5 s apart, 40 s after attaching (dump1..3.txt);
# - stops when the harness timer ends (OUT/LABEL/await-writes.json), snapshots stop.tsv, copies prof.jfr out and
#   converts it: wall -> wall.collapsed, wall-runnable.collapsed, wall-sleeping.collapsed, wall.html;
#   cpu -> cpu.collapsed, cpu-nothreads.collapsed, cpu.html; keeps the server's recent warnings in jvm-warnings.txt.
# times.txt records each step's epoch time.
# Environment: AP (required: an unpacked async-profiler 4.x for linux-x64); OUT (harness run directory parent,
#   default $HOME/copybench/runs, as in rig/params.env); TAPSTATE_CONTAINER (default copybench-ts);
#   OUT_DIR (default $HOME/probe/LABEL).
# Runs until the replay ends, so start it detached: setsid nohup sh profiling/asprof-replay.sh LABEL wall > prof.out 2>&1 &
set -e
LABEL=${1:?usage: asprof-replay.sh LABEL wall|cpu}
MODE=${2:?usage: asprof-replay.sh LABEL wall|cpu}
AP=${AP:?set AP to the async-profiler directory}
RUNS=${OUT:-$HOME/copybench/runs}
LOG=$RUNS/$LABEL.log
RUN=$RUNS/$LABEL
C=${TAPSTATE_CONTAINER:-copybench-ts}
D=${OUT_DIR:-$HOME/probe/$LABEL}
case $MODE in
  wall) EVENTS="wall" INT=20ms ;;
  cpu) EVENTS="cpu itimer" INT=10ms ;;
  *) echo "asprof-replay: MODE must be wall or cpu" >&2; exit 2 ;;
esac
mkdir -p "$D"; cd "$D"
ts() { echo "$1 $(date +%s.%N)" >> times.txt; }
snap() {
  ts "$1"
  for t in /proc/$PID/task/*; do
    printf '%s\t%s\t%s\n' "${t##*/}" "$(cat $t/comm 2>/dev/null)" "$(cat $t/stat 2>/dev/null)"
  done > "$1.tsv"
}
# Copy the profiler in while the server is stopped for the prewrite, away from the snapshot and the replay.
until grep -q '^== stop the pipeline' "$LOG" 2>/dev/null; do sleep 1; done
until [ "$(docker inspect -f '{{.State.Running}}' $C)" = false ]; do sleep 0.5; done
docker cp "$AP" $C:/tmp/ap
ts copied
until grep -q '^== start the Tapstate server' "$LOG" 2>/dev/null; do sleep 0.5; done
ts marker
PID=
until [ -n "$PID" ]; do
  CPID=$(docker inspect -f '{{.State.Pid}}' $C 2>/dev/null || true)
  if [ -n "$CPID" ] && [ "$CPID" != 0 ]; then
    for p in $CPID $(pgrep -P $CPID); do [ "$(cat /proc/$p/comm 2>/dev/null)" = java ] && PID=$p && break; done
  fi
  [ -n "$PID" ] || sleep 0.2
done
U=$(stat -c %u:%g /proc/$PID)
ts "jvm_pid $PID uid $U"
# The JVM answers the attach only once it is up; retry for about 30 s.
OK=
i=0
while [ -z "$OK" ] && [ $i -lt 100 ]; do
  for e in $EVENTS; do
    if docker exec -u "$U" $C /tmp/ap/bin/asprof start -e $e -i $INT -t -o jfr -f /tmp/prof.jfr 1 >> asprof.out 2>&1; then
      OK=$e; break
    fi
  done
  [ -n "$OK" ] || { i=$((i + 1)); sleep 0.3; }
done
ts "attached event=$OK tries=$i"
[ -n "$OK" ] || exit 1
snap start
# Thread dumps go through asprof's jattach: the server image's JRE has no jcmd.
[ "$MODE" != wall ] || ( sleep 40; for i in 1 2 3; do ts "dump$i"; docker exec -u "$U" $C /tmp/ap/bin/asprof jcmd 1 Thread.print > dump$i.txt 2>&1; [ $i = 3 ] || sleep 5; done ) &
until [ -e "$RUN/await-writes.json" ]; do sleep 0.5; done
snap stop
docker exec -u "$U" $C /tmp/ap/bin/asprof stop 1 >> asprof.out 2>&1
ts stopped
docker cp $C:/tmp/prof.jfr prof.jfr
ts copied_jfr
docker logs --since 30m $C 2>&1 | grep -iE 'warn|perf|profiler' | tail -n 20 > jvm-warnings.txt
J=$AP/bin/jfrconv
if [ "$MODE" = wall ]; then
  $J --wall -t -o collapsed prof.jfr wall.collapsed
  $J --wall -t --state runnable -o collapsed prof.jfr wall-runnable.collapsed
  $J --wall -t --state sleeping -o collapsed prof.jfr wall-sleeping.collapsed
  $J --wall -t -o html prof.jfr wall.html
else
  $J --cpu -t -o collapsed prof.jfr cpu.collapsed
  $J --cpu -o collapsed prof.jfr cpu-nothreads.collapsed
  $J --cpu -t -o html prof.jfr cpu.html
fi >> asprof.out 2>&1
ts finished
