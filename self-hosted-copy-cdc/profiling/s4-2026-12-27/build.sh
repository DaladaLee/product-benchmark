#!/bin/sh
# build.sh TAG COMMIT SRC_TGZ: on the Bench Host. Builds copybench/tapstate:TAG on the runtime node from
# copybench/tapstate:1b8c0e08 with adapters/adapter-mongo-store recompiled from SRC_TGZ (a tar.gz of that module's
# sources at COMMIT, e.g. `git archive COMMIT adapters/adapter-mongo-store | gzip`), via ../patch-image-module.sh.
# With LOAD=1 it first loads the base image tarball from ~/copybench/artifacts into the runtime node.
# BASE (default copybench/tapstate:1b8c0e08) and MODULE (default adapters/adapter-mongo-store) stack a second
# module onto an image built before, e.g. runtime/srs onto the insert-new image; SRC_TGZ then holds MODULE.
#   LOAD=1 sh build.sh 1b8c0e08-split 1b14f236cb82a1d21026ddd8f9a0ce9b03f54a91 ~/s4/src-1b14f236c.tgz
#   BASE=copybench/tapstate:split-insert-new MODULE=runtime/srs sh build.sh wip-s1 <commit> ~/s4/src-s1-srs.tgz
# SOURCES (space-separated .java paths) recompiles only those classes instead (../patch-image-classes.sh), which also
# reaches the app module's BOOT-INF/classes; SRC_TGZ then holds those files.
set -e
D=$(cd "$(dirname "$0")" && pwd)
. "$D/lib.sh"
TAG=$1 COMMIT=$2 SRC=$3 BASE=${BASE:-copybench/tapstate:1b8c0e08} MODULE=${MODULE:-adapters/adapter-mongo-store}
if [ "${LOAD:-}" = 1 ]; then
  { echo "base64 -d > /tmp/base.tgz <<'IMGEOF'"; base64 "$HOME/copybench/artifacts/tapstate-1b8c0e08.tar.gz"; echo IMGEOF
    echo "gunzip -c /tmp/base.tgz | docker load; rm -f /tmp/base.tgz"; } | on runtime
  log "base image loaded"
fi
{ echo "rm -rf ~/src-$COMMIT; mkdir -p ~/src-$COMMIT; base64 -d <<'SRCEOF' | tar xz -C ~/src-$COMMIT"; base64 "$SRC"; echo SRCEOF
  echo "cat > ~/patch-image-module.sh <<'SHEOF'"; cat "$D/../patch-image-module.sh"; echo SHEOF
  echo "cat > ~/patch-image-classes.sh <<'SHEOF'"; cat "$D/../patch-image-classes.sh"; echo SHEOF
  if [ -n "${SOURCES:-}" ]; then
    echo "SRC_DIR=~/src-$COMMIT sh ~/patch-image-classes.sh $BASE copybench/tapstate:$TAG $COMMIT $SOURCES"
  else
    echo "SRC_DIR=~/src-$COMMIT sh ~/patch-image-module.sh $BASE copybench/tapstate:$TAG $COMMIT $MODULE"
  fi
} | on runtime
log "built copybench/tapstate:$TAG from $COMMIT (${SOURCES:-$MODULE} onto $BASE)"
