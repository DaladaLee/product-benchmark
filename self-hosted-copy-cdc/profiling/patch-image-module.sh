#!/bin/sh
# Usage: SRC_DIR=<tapstate sources at COMMIT> sh profiling/patch-image-module.sh BASE_IMAGE NEW_TAG COMMIT MODULE_DIR
# On a host with Docker and BASE_IMAGE (the runtime host). Builds NEW_TAG: BASE_IMAGE with every class of one module
# recompiled from SRC_DIR/MODULE_DIR/src/main/java and written into that module's jar
# (BOOT-INF/lib/<basename of MODULE_DIR>-<version>.jar); the other jars and the classes outside the module stay as
# they are. The module is compiled with javac 21 (eclipse-temurin:21-jdk) against the image's own classes and every
# other jar of the image.
# SRC_DIR must hold COMMIT's sources, e.g. `git -C <tapstate checkout> archive COMMIT MODULE_DIR | tar x -C SRC_DIR`.
# NEW_TAG gets the label io.tapstate.benchmark.patched-commit=COMMIT and keeps the base revision label.
# Example (the split-bounds image of the Copy profile):
#   SRC_DIR=~/split-src sh profiling/patch-image-module.sh copybench/tapstate:1b8c0e08 copybench/tapstate:1b8c0e08-split \
#     1b14f236cb82a1d21026ddd8f9a0ce9b03f54a91 adapters/adapter-mongo-store
# Prints the number of sources and classes, then the new image's id, base revision label and patched-commit label.
set -eu
USAGE="usage: SRC_DIR=<dir> patch-image-module.sh BASE_IMAGE NEW_TAG COMMIT MODULE_DIR"
BASE=${1:?$USAGE}
TAG=${2:?$USAGE}
COMMIT=${3:?$USAGE}
MODULE_DIR=${4:?$USAGE}
SRC_DIR=${SRC_DIR:?$USAGE}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT

mkdir -p "$W/src" "$W/cp" "$W/BOOT-INF/lib"
cp -R "$SRC_DIR/$MODULE_DIR/src/main/java/." "$W/src/"
C=$(docker create "$BASE"); docker cp "$C:/opt/tapstate/tapstate.jar" "$W/tapstate.jar"; docker rm -v "$C" > /dev/null
(cd "$W" && unzip -q tapstate.jar -d x)
module=$(basename "$MODULE_DIR")
MS=$(cd "$W/x/BOOT-INF/lib" && ls "$module"-[0-9]*.jar)
[ "$(echo "$MS" | wc -l)" -eq 1 ] || { echo "patch-image-module: want one $module-<version>.jar, found: $MS" >&2; exit 1; }
# Compile against every jar but the module's own, so no class resolves to its unpatched copy.
cp "$W"/x/BOOT-INF/lib/*.jar "$W/cp/" && rm "$W/cp/$MS"
J="docker run --rm -u $(id -u):$(id -g) -v $W:/w -w /w eclipse-temurin:21-jdk"
docker pull -q eclipse-temurin:21-jdk > /dev/null
(cd "$W" && find src -name '*.java' > sources.txt); echo "sources $(wc -l < "$W/sources.txt")"
$J javac --release 21 -proc:none -nowarn -d out -cp "x/BOOT-INF/classes:cp/*" @sources.txt
echo "compiled $(find "$W/out" -name '*.class' | wc -l) classes"
cp "$W/x/BOOT-INF/lib/$MS" "$W/BOOT-INF/lib/"
$J sh -c "cd out && jar uf ../BOOT-INF/lib/$MS \$(find * -name '*.class')"
# Spring Boot reads nested jars only when they are stored uncompressed (-0).
cp "$W/tapstate.jar" "$W/tapstate-patched.jar"
$J jar -u0f tapstate-patched.jar "BOOT-INF/lib/$MS"

C=$(docker create "$BASE"); docker cp "$W/tapstate-patched.jar" "$C:/opt/tapstate/tapstate.jar"
docker commit --change "LABEL io.tapstate.benchmark.patched-commit=$COMMIT" "$C" "$TAG" > /dev/null; docker rm -v "$C" > /dev/null
docker image inspect -f '{{.Id}} {{index .Config.Labels "org.opencontainers.image.revision"}} {{index .Config.Labels "io.tapstate.benchmark.patched-commit"}}' "$TAG"
