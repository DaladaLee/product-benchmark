#!/bin/sh
# sample-node-start.sh ROLE DIR: run ON the node to be sampled. Starts sample-host.sh (next to this script) in the
# background, detached from the calling session, writing DIR/sample-ROLE.jsonl (stderr DIR/sample-ROLE.err) and
# its pid to DIR/pid. Fails if a sampler for DIR is already running or prints nothing within 5 s.
#   sh rig/sample-node-start.sh target ~/samples/small-3
# Stop it with rig/sample-node-stop.sh DIR.
set -eu
ROLE=${1:?usage: sample-node-start.sh ROLE DIR}
DIR=${2:?usage: sample-node-start.sh ROLE DIR}
HERE=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$DIR"
if [ -f "$DIR/pid" ] && kill -0 "$(cat "$DIR/pid")" 2>/dev/null; then
  echo "sample-node-start: a sampler already runs for $DIR (pid $(cat "$DIR/pid"))" >&2; exit 1
fi
setsid nohup sh "$HERE/sample-host.sh" "$ROLE" 1 > "$DIR/sample-$ROLE.jsonl" 2> "$DIR/sample-$ROLE.err" < /dev/null &
echo $! > "$DIR/pid"
i=0
until [ -s "$DIR/sample-$ROLE.jsonl" ]; do
  kill -0 "$(cat "$DIR/pid")" 2>/dev/null || { echo "sample-node-start: sampler exited" >&2; cat "$DIR/sample-$ROLE.err" >&2; exit 1; }
  i=$((i + 1)); [ "$i" -le 5 ] || { echo "sample-node-start: no output after 5 s" >&2; exit 1; }
  sleep 1
done
echo "sample-node-start: $ROLE pid $(cat "$DIR/pid") -> $DIR/sample-$ROLE.jsonl"
