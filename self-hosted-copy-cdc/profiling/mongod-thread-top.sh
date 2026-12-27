#!/bin/sh
# Usage: sh profiling/mongod-thread-top.sh OUT_FILE [SNAPSHOTS]
# On a DB host, started before the replay. Records per-thread CPU of the host's mongod with top in batch mode,
# one snapshot every 2 s, SNAPSHOTS times (default 330, 11 minutes), into OUT_FILE, detached. Summarize the replay
# afterwards with mongod_thread_top.py.
set -e
OUT_FILE=${1:?usage: mongod-thread-top.sh OUT_FILE [SNAPSHOTS]}
N=${2:-330}
P=$(pgrep -x mongod | head -1)
[ -n "$P" ] || { echo "mongod-thread-top: no mongod process" >&2; exit 1; }
echo "mongod pid $P"
mkdir -p "$(dirname "$OUT_FILE")"
nohup sh -c "top -H -b -d 2 -n $N -p $P > '$OUT_FILE' 2>&1" > /dev/null 2>&1 &
