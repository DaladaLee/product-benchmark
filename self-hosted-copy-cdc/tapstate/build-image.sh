#!/bin/sh
# build-image.sh [REVISION]
# Builds the Tapstate server image (Dockerfile target "server", no bundled connectors) from one
# public tapstate revision and tags it copybench/tapstate:<first 8 hex of REVISION>.
#   REVISION  full commit SHA; default TAPSTATE_REVISION of rig/pins.env
#   SRC       git checkout to export the revision from (default $HOME/copybench/tapstate, cloned
#             from https://github.com/tapstate/tapstate when missing). The checkout is only read:
#             the revision is exported with `git archive` into a temporary build directory, so local
#             edits and branches never reach the image.
# Maven runs in maven:3.9-eclipse-temurin-21 with the Docker volume copybench-ts-m2 as its local
# repository, so the host needs only git and Docker with the buildx plugin (the Dockerfile's other
# targets name build contexts the legacy builder cannot skip), plus access to Maven Central and the
# Ubuntu archive. Prints the image id and its org.opencontainers.image.revision label.
# rig/run-on-cluster.sh loads the image on the runtime from a tarball (names from rig/pins.env):
#   docker save copybench/tapstate:1b8c0e08 | gzip > ~/copybench/artifacts/tapstate-1b8c0e08.tar.gz
set -eu
. "$(cd "$(dirname "$0")" && pwd)/../rig/pins.env"
REV=${1:-$TAPSTATE_REVISION}
SRC=${SRC:-$HOME/copybench/tapstate}
TAG=copybench/tapstate:$(printf '%s' "$REV" | cut -c1-8)
echo "$REV" | grep -Eq '^[0-9a-f]{40}$' || { echo "REVISION must be a full 40-hex commit SHA" >&2; exit 2; }
docker buildx version >/dev/null 2>&1 || { echo "docker buildx (BuildKit) is required" >&2; exit 1; }
if [ ! -d "$SRC/.git" ]; then
  git clone -q https://github.com/tapstate/tapstate "$SRC"
fi
git -C "$SRC" cat-file -e "$REV^{commit}" 2>/dev/null || git -C "$SRC" fetch -q origin "$REV"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/copybench-ts-build.XXXXXXXX")
trap 'rm -rf "$WORK"' EXIT
git -C "$SRC" archive "$REV" | tar -x -C "$WORK"
echo "building $TAG from $REV"
START=$(date +%s)
# Maven runs as root in the container; hand the build tree back so the trap can remove it.
docker run --rm -v "$WORK":/src -v copybench-ts-m2:/root/.m2 -w /src maven:3.9-eclipse-temurin-21 \
  sh -c "mvn -q -B -pl app -am -DskipTests package; rc=\$?; chown -R $(id -u):$(id -g) /src; exit \$rc"
DOCKER_BUILDKIT=1 docker build -q -f "$WORK/deploy/docker/Dockerfile" --target server \
  --build-arg TAPSTATE_REVISION="$REV" -t "$TAG" "$WORK" >/dev/null
echo "built in $(( $(date +%s) - START ))s"
docker image inspect --format '{{.Id}} {{index .Config.Labels "org.opencontainers.image.revision"}} {{.Size}}' "$TAG"
