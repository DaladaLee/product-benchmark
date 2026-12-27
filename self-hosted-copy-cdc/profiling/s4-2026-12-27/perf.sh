#!/bin/sh
# perf.sh LABEL SECONDS: store node, launched detached during LABEL's replay. CPU profile of mongod with Linux perf
# (999 Hz, frame-pointer call graphs) for SECONDS, then per-thread and per-symbol reports.
# Writes ~/probe/LABEL/: perf.data, perf-threads.txt (samples per thread), perf-busy.txt (symbols of the busiest
# conn thread, self and children), perf-all.txt (symbols of all threads).
#   setsid nohup sh perf.sh b_medium_l1 60 > /dev/null 2>&1 < /dev/null &
set -e
LABEL=$1 SEC=$2
D=$HOME/probe/$LABEL
mkdir -p "$D"; cd "$D"
P=$(pgrep -x mongod | head -1)
echo "perf start $(date +%s%3N) pid $P" >> perf-times.txt
sudo perf record -F 999 -g -p "$P" -o perf.data -- sleep "$SEC" > perf-record.out 2>&1
echo "perf stop $(date +%s%3N)" >> perf-times.txt
sudo chown "$(id -u)" perf.data
perf report -i perf.data --stdio --no-children --sort comm,tid 2> /dev/null | grep -v '^#' | grep -v '^$' | head -40 > perf-threads.txt
T=$(perf report -i perf.data --stdio --no-children --sort tid 2> /dev/null | grep -v '^#' | grep -v '^$' | awk '$0 ~ /conn/ {print $2; exit}' | cut -d: -f1)
echo "busiest conn tid $T" > perf-busy.txt
perf report -i perf.data --stdio --no-children --tid "$T" --sort sym -g none --percent-limit 0.3 2> /dev/null | grep -v '^$' >> perf-busy.txt
perf report -i perf.data --stdio --children --tid "$T" --sort sym -g none --percent-limit 1 2> /dev/null | grep -v '^$' > perf-busy-children.txt
perf report -i perf.data --stdio --no-children --sort comm,sym -g none --percent-limit 0.3 2> /dev/null | grep -v '^$' > perf-all.txt
echo "perf reports done $(date +%s%3N)" >> perf-times.txt
