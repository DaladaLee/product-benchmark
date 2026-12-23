#!/bin/sh
# reset-runtime.sh [install]: run ON the runtime node. Removes the Tapstate server container copybench-ts, its
# data volume and the administrator credentials, then drops the OS page cache. With "install", installs a fresh
# server with tapstate/install.sh (storage on STORE_URI) and checks that it has no pipelines.
#   STORE_URI='mongodb://10.0.0.12:27017/?replicaSet=rs-store' sh rig/reset-runtime.sh install
# Reset the store node first (rig/reset-db-node.sh store): a fresh installation needs empty storage databases.
# The last line is JSON: {"role","tapstateRemoved","installed","pipelines","ok"}; exits 1 unless ok.
# Environment:
#   STORE_URI       State Store URI (needed with install)
#   TAPSTATE_CREDS  credentials file (default ~/copybench/creds.json)
#   TAPSTATE_IMAGE  server image (default copybench/tapstate:1b8c0e08)
#   CONNECTORS      directory holding mongodb-connector.jar (default ~/copybench/artifacts)
set -eu
MODE=${1:-}
case $MODE in ''|install) ;; *) echo "usage: reset-runtime.sh [install]" >&2; exit 2 ;; esac
HERE=$(cd "$(dirname "$0")" && pwd)
N=copybench-ts
PORT=8080
CREDS=${TAPSTATE_CREDS:-$HOME/copybench/creds.json}
IMAGE=${TAPSTATE_IMAGE:-copybench/tapstate:1b8c0e08}
export CONNECTORS=${CONNECTORS:-$HOME/copybench/artifacts}

if docker container inspect "$N" > /dev/null 2>&1; then
  docker stop -t 60 "$N" > /dev/null
  docker rm -v "$N" > /dev/null
fi
if docker volume inspect "$N-data" > /dev/null 2>&1; then docker volume rm "$N-data" > /dev/null; fi
rm -f "$CREDS"
REMOVED=true
docker container inspect "$N" > /dev/null 2>&1 && REMOVED=false
docker volume inspect "$N-data" > /dev/null 2>&1 && REMOVED=false
sync
echo 3 | sudo tee /proc/sys/vm/drop_caches > /dev/null

PIPELINES=null
if [ "$MODE" = install ]; then
  : "${STORE_URI:?set STORE_URI for install}"
  mkdir -p "$(dirname "$CREDS")"
  NET=host sh "$HERE/../tapstate/install.sh" "$N" "$IMAGE" "$PORT" "$STORE_URI" "$CREDS"
  PIPELINES=$(python3 - "$PORT" "$CREDS" <<'EOF'
import json, sys, urllib.request
u = "http://127.0.0.1:%s" % sys.argv[1]
c = json.load(open(sys.argv[2]))
req = urllib.request.Request(u + "/auth/login", json.dumps(c).encode(), {"Content-Type": "application/json"})
t = json.loads(urllib.request.urlopen(req, timeout=30).read())["token"]
p = json.loads(urllib.request.urlopen(urllib.request.Request(u + "/api/pipelines",
        headers={"Authorization": "Bearer " + t}), timeout=30).read())
print(json.dumps([x["id"] for x in p["items"]]))
EOF
)
fi

OK=$REMOVED
[ "$MODE" != install ] || [ "$PIPELINES" = "[]" ] || OK=false
echo "{\"role\": \"runtime\", \"tapstateRemoved\": $REMOVED, \"installed\": $([ "$MODE" = install ] && echo true || echo false), \"pipelines\": $PIPELINES, \"ok\": $OK}"
[ "$OK" = true ]
