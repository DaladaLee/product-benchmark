#!/bin/sh
# reset-db-node.sh ROLE: run ON a bench Copy cluster DB node (ROLE = source, store or target) as a user
# with sudo. Puts the node's MongoDB back into its freshly bootstrapped state, then prints a verification.
#   sh reset-db-node.sh target
# Steps: stop and remove the mongod container with its anonymous volume -> empty /var/lib/bench-mongo ->
# start mongod again exactly as the bench bootstrap does (image digest, command, bind mount, host network,
# restart policy, nofile ulimit; recorded with docker inspect on a provisioned DB node) -> initiate the single-member
# replica set rs-ROLE with this node's private address -> drop the OS page cache -> verify.
# The last line is JSON: {"role","resetStartMs","databases","oplogFirstTs","state","ok"}. Exits 1 unless
# only admin/config/local exist, the oplog's first entry is not older than the reset and the member is PRIMARY.
set -eu
ROLE=${1:?usage: reset-db-node.sh source|store|target}
case $ROLE in source|store|target) ;; *) echo "reset-db-node: unknown role $ROLE" >&2; exit 2 ;; esac
RS=rs-$ROLE
NAME=mongod
DATA=/var/lib/bench-mongo
IMAGE=mongo@sha256:798193aa1672bb8afd04afd2d1cca5db88e9f2f4a269215e984fbb9ecebcdee5
# The replica set member is addressed by the node's private IPv4, the source address of its default route.
ADDR=$(ip -4 route get 1.1.1.1 | awk '{for (i = 1; i < NF; i++) if ($i == "src") print $(i + 1)}')
[ -n "$ADDR" ] || { echo "reset-db-node: no private address found" >&2; exit 1; }
START_MS=$(date +%s%3N)
sh_mongo() { sudo docker exec "$NAME" mongosh --quiet --eval "$1"; }

echo "reset-db-node: role=$ROLE rs=$RS addr=$ADDR start=$START_MS"
if sudo docker container inspect "$NAME" > /dev/null 2>&1; then
  sudo docker stop -t 60 "$NAME" > /dev/null
  sudo docker rm -v "$NAME" > /dev/null
fi
# Empty the data directory but keep it, with its owner and mode, as the bind mount source.
sudo find "$DATA" -mindepth 1 -delete
[ -z "$(sudo ls -A "$DATA")" ] || { echo "reset-db-node: $DATA is not empty" >&2; exit 1; }

sudo docker run -d --name "$NAME" --network host --restart unless-stopped --ulimit nofile=64000:64000 \
  -v "$DATA":/data/db "$IMAGE" mongod --replSet "$RS" --bind_ip_all --port 27017 > /dev/null
i=0
until sh_mongo 'db.adminCommand({ping: 1}).ok' > /dev/null 2>&1; do
  i=$((i + 1)); [ "$i" -le 60 ] || { echo "reset-db-node: mongod did not start" >&2; exit 1; }; sleep 1
done
sh_mongo "rs.initiate({_id: '$RS', members: [{_id: 0, host: '$ADDR:27017'}]}).ok" > /dev/null
i=0
until [ "$(sh_mongo 'db.hello().isWritablePrimary' 2>/dev/null)" = true ]; do
  i=$((i + 1)); [ "$i" -le 60 ] || { echo "reset-db-node: $RS did not elect a primary" >&2; exit 1; }; sleep 1
done

sync
echo 3 | sudo tee /proc/sys/vm/drop_caches > /dev/null

sh_mongo "
const dbs = db.adminCommand({listDatabases: 1, nameOnly: true}).databases.map(d => d.name).sort();
const first = db.getSiblingDB('local').oplog.rs.find().sort({\$natural: 1}).limit(1).next();
const state = rs.status().members[0].stateStr;
const fresh = first.ts.getHighBits() * 1000 >= Math.floor($START_MS / 1000) * 1000;
const ok = JSON.stringify(dbs) === JSON.stringify(['admin', 'config', 'local']) && fresh && state === 'PRIMARY';
print(JSON.stringify({role: '$ROLE', resetStartMs: $START_MS, databases: dbs, oplogFirstTs: first.ts.getHighBits(),
  host: rs.conf().members[0].host, state: state, ok: ok}));
if (!ok) quit(1);"
