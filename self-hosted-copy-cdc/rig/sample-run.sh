#!/bin/sh
# sample-run.sh OUT_DIR STOP_FILE: run sample-host.sh on every role in HOSTS (one ssh session per host, the
# per-second loop runs remotely) until STOP_FILE exists or this script gets SIGTERM/SIGINT.
# Writes OUT_DIR/sample-<role>.jsonl (stderr in OUT_DIR/sample-<role>.err).
#   HOSTS="runtime=ubuntu@10.0.0.1 source=ubuntu@10.0.0.2 store=ubuntu@10.0.0.3 target=ubuntu@10.0.0.4"
#   SSH_OPTS="-i ~/.ssh/bench.pem"   optional extra ssh options; INTERVAL=1 seconds between samples
#   A host of "local" samples this machine without ssh.
# Exits non-zero if a sampler fails to start (e.g. unreachable host) or stops before STOP_FILE / SIGTERM.
# Then: python3 sample_summary.py OUT_DIR [phases.jsonl]
set -eu
OUT=$1; STOP=$2
: "${HOSTS:?set HOSTS=\"role=user@host ...\"}"
INTERVAL=${INTERVAL:-1}; SSH_OPTS=${SSH_OPTS:-}
HERE=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$OUT"

for rh in $HOSTS; do
  role=${rh%%=*}; host=${rh#*=}
  case "$role" in ''|*[!a-zA-Z0-9_-]*) echo "sample-run: bad role in '$rh'" >&2; exit 2 ;; esac
  if [ -z "$host" ] || [ "$host" = "$rh" ]; then echo "sample-run: expected role=host, got '$rh'" >&2; exit 2; fi
done

PIDS=""
for rh in $HOSTS; do
  role=${rh%%=*}; host=${rh#*=}
  if [ "$host" = local ]; then
    sh "$HERE/sample-host.sh" "$role" "$INTERVAL" > "$OUT/sample-$role.jsonl" 2> "$OUT/sample-$role.err" &
  else
    # shellcheck disable=SC2086
    ssh $SSH_OPTS -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=10 "$host" \
      sh -s -- "$role" "$INTERVAL" < "$HERE/sample-host.sh" > "$OUT/sample-$role.jsonl" 2> "$OUT/sample-$role.err" &
  fi
  PIDS="$PIDS $role:$!"
done

stop_all() { for rp in $PIDS; do kill "${rp#*:}" 2>/dev/null || true; done; wait || true; }
# Report the first sampler that is no longer running, with its stderr.
check_alive() {
  for rp in $PIDS; do
    kill -0 "${rp#*:}" 2>/dev/null && continue
    echo "sample-run: sampler for role '${rp%%:*}' stopped unexpectedly; stderr:" >&2
    sed 's/^/  /' "$OUT/sample-${rp%%:*}.err" >&2
    return 1
  done
}

STOPPED=0
trap 'STOPPED=1' TERM INT

# Every sampler prints its meta line first; give ssh up to ConnectTimeout plus a margin.
i=0
while :; do
  check_alive || { stop_all; exit 1; }
  ready=1
  for rp in $PIDS; do [ -s "$OUT/sample-${rp%%:*}.jsonl" ] || ready=0; done
  [ "$ready" = 1 ] && break
  i=$((i + 1)); [ "$i" -le 15 ] || { echo "sample-run: no output after 15 s from:$PIDS" >&2; stop_all; exit 1; }
  sleep 1
done
echo "sample-run: sampling$PIDS -> $OUT" >&2

while [ "$STOPPED" = 0 ] && [ ! -e "$STOP" ]; do
  check_alive || { stop_all; exit 1; }
  sleep 1
done
stop_all
echo "sample-run: stopped" >&2
