#!/bin/sh
# Usage: sh profiling/thread-snapshot.sh LABEL
# On the runtime host, started next to a B run (rig/run-copy.sh LABEL). 40 s after the server starts for the
# replay, writes two snapshots of every server JVM thread 10 s apart, one line per thread (tid, comm, the full
# /proc/<jvm>/task/<tid>/stat), into OUT_DIR/t0.tsv and t1.tsv. The difference of utime + stime (fields 14 and 15
# of stat, in ticks of clk_tck) between them is each thread's CPU over those 10 s. Then three thread dumps 5 s
# apart (dump1..3.txt) when the container has jcmd or jstack. times.txt records each step's epoch time, the JVM
# pid, clk_tck and nproc.
# Environment: OUT (harness run directory parent, default $HOME/copybench/runs); TAPSTATE_CONTAINER (default
#   copybench-ts); OUT_DIR (default $HOME/probe/LABEL).
set -e
LABEL=${1:?usage: thread-snapshot.sh LABEL}
LOG=${OUT:-$HOME/copybench/runs}/$LABEL.log
C=${TAPSTATE_CONTAINER:-copybench-ts}
D=${OUT_DIR:-$HOME/probe/$LABEL}
mkdir -p "$D"; cd "$D"
until grep -q '^== start the Tapstate server' "$LOG" 2>/dev/null; do sleep 1; done
echo "marker $(date +%s.%N)" > times.txt
sleep 40
CPID=$(docker inspect -f '{{.State.Pid}}' $C)
PID=$CPID
for p in $CPID $(pgrep -P $CPID); do [ "$(cat /proc/$p/comm 2>/dev/null)" = java ] && PID=$p && break; done
U=$(stat -c %u:%g /proc/$PID)
echo "jvm_pid $PID threads $(ls /proc/$PID/task | wc -l) clk_tck $(getconf CLK_TCK) nproc $(nproc)" >> times.txt
snap() {
  echo "$1 $(date +%s.%N)" >> times.txt
  for t in /proc/$PID/task/*; do
    printf '%s\t%s\t%s\n' "${t##*/}" "$(cat $t/comm 2>/dev/null)" "$(cat $t/stat 2>/dev/null)"
  done > "$1.tsv"
}
snap t0
sleep 10
snap t1
for tool in jcmd jstack; do
  docker exec $C sh -c "command -v $tool" > /dev/null 2>&1 || continue
  [ $tool = jcmd ] && CMD="jcmd 1 Thread.print" || CMD="jstack 1"
  for i in 1 2 3; do
    echo "dump$i $(date +%s.%N)" >> times.txt
    docker exec -u "$U" $C $CMD > dump$i.txt 2>&1
    [ $i = 3 ] || sleep 5
  done
  break
done
echo "done $(date +%s.%N)" >> times.txt
