#!/bin/sh
# host-facts.sh ROLE DATA_DIR: run ON a node. Prints one JSON object with this host's hardware and environment;
# read-only, needs no python3. rig/run-on-cluster.sh collects it from every node into each run's env.json.
#   sh rig/host-facts.sh target /var/lib/bench-mongo
# Fields: role; instanceType and availabilityZone from EC2 IMDSv2 (null when IMDS does not answer within 2 s);
# vcpus (online); memTotalKib (/proc/meminfo); os (PRETTY_NAME of /etc/os-release); kernel (uname -r);
# javaVersion (`java -version` lines on this host, null without java); disks (lsblk: name, model, serial, which
# is the volume id without its hyphen on an EBS NVMe device (vol0abc… for vol-0abc…), size in bytes, rotational, type); dataFilesystem (findmnt of the
# filesystem holding DATA_DIR, null when DATA_DIR does not exist). A probe that fails yields null, never an exit.
# EBS IOPS and throughput are not visible from inside the instance; look them up by the volume id.
# The IMDS session token stays in a shell variable and reaches curl on stdin only.
set -eu
ROLE=${1:?usage: host-facts.sh ROLE DATA_DIR}
DATA_DIR=${2:?usage: host-facts.sh ROLE DATA_DIR}

# jstr: stdin as a JSON string, null when empty.
jstr() {
  awk 'BEGIN { s = "" }
    { gsub(/\\/, "\\\\"); gsub(/"/, "\\\""); gsub(/\t/, "\\t"); s = (NR > 1) ? s "\\n" $0 : $0 }
    END { if (NR == 0 || s == "") print "null"; else print "\"" s "\"" }'
}
# json CMD...: the command's output when it succeeds and prints something, else null.
json() { out=$("$@" 2>/dev/null) && [ -n "$out" ] && printf '%s\n' "$out" || echo null; }

IMDS=http://169.254.169.254/latest
TOKEN=$(curl -sf --connect-timeout 1 --max-time 2 -X PUT -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' \
  "$IMDS/api/token" 2>/dev/null) || TOKEN=
imds() {
  [ -n "$TOKEN" ] || return 0
  printf 'X-aws-ec2-metadata-token: %s\n' "$TOKEN" \
    | curl -sf --connect-timeout 1 --max-time 2 -H @- "$IMDS/meta-data/$1" 2>/dev/null || true
}

cat <<EOF
{"role": $(printf '%s' "$ROLE" | jstr),
 "instanceType": $(imds instance-type | jstr),
 "availabilityZone": $(imds placement/availability-zone | jstr),
 "vcpus": $(json getconf _NPROCESSORS_ONLN),
 "memTotalKib": $(json awk '/^MemTotal:/ { print $2 }' /proc/meminfo),
 "os": $( (. /etc/os-release && printf '%s' "$PRETTY_NAME") 2>/dev/null | jstr),
 "kernel": $(uname -r | jstr),
 "javaVersion": $( (! command -v java > /dev/null || java -version 2>&1) | grep -v '^Picked up' | jstr),
 "disks": $(json lsblk -J -b -d -e 1,7 -o NAME,MODEL,SERIAL,SIZE,ROTA,TYPE),
 "dataFilesystem": $(json findmnt -J -b -o SOURCE,TARGET,FSTYPE,SIZE -T "$DATA_DIR")}
EOF
