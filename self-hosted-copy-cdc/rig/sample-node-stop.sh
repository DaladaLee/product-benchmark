#!/bin/sh
# sample-node-stop.sh DIR: run ON the sampled node. Stops the sampler started by sample-node-start.sh for DIR and
# reports how many samples it wrote. Fails if the sampler had already died (its samples would be incomplete).
#   sh rig/sample-node-stop.sh ~/samples/small-3
set -eu
DIR=${1:?usage: sample-node-stop.sh DIR}
PID=$(cat "$DIR/pid")
kill -0 "$PID" 2>/dev/null || { echo "sample-node-stop: sampler $PID was not running" >&2; cat "$DIR"/sample-*.err >&2; exit 1; }
kill "$PID"
i=0
while kill -0 "$PID" 2>/dev/null; do
  i=$((i + 1)); [ "$i" -le 10 ] || { echo "sample-node-stop: sampler $PID did not stop" >&2; exit 1; }
  sleep 1
done
rm -f "$DIR/pid"
echo "sample-node-stop: stopped $PID, $(cat "$DIR"/sample-*.jsonl | wc -l) lines in $DIR"
