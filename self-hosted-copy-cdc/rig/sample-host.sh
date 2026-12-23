#!/bin/sh
# sample-host.sh ROLE [INTERVAL_S]: every INTERVAL_S (default 1) print one JSON line with this host's CPU %
# (100 = whole machine) and, for every mongod and java process, CPU % (100 = one vCPU), RSS (VmRSS) and
# peak RSS (VmHWM), all read from /proc; read-only. The first line is {"t","role","vcpus","clk_tck"}.
# Runs until killed or its stdout closes. Started by sample-run.sh, locally or as
#   ssh HOST sh -s -- ROLE 1 < sample-host.sh
set -eu
ROLE=$1; INTERVAL=${2:-1}
# NUL-to-newline for /proc/<pid>/cmdline, run by awk through sh -c; passed via ENVIRON because awk -v
# would expand the escapes.
# shellcheck disable=SC2089,SC2090
export CMDLINE_TR='tr "\000" "\012" <'
exec awk -v role="$ROLE" -v interval="$INTERVAL" -v hz="$(getconf CLK_TCK)" '
function now(   c, t) { c = "date +%s%3N"; c | getline t; close(c); return t + 0 }
function first_line(f,   l) { l = ""; if ((getline l < f) <= 0) l = ""; close(f); return l }
function jstr(s) { gsub(/\\/, "\\\\", s); gsub(/"/, "\\\"", s); return "\"" s "\"" }
function base(s) { sub(/.*\//, "", s); return s }
# Java main class, jar or module, so the Tapstate server and the benchmark client can be told apart.
function java_main(pid,   c, a, n, x, i, m) {
  c = ENVIRON["CMDLINE_TR"] " /proc/" pid "/cmdline"; n = 0
  while ((c | getline x) > 0) a[++n] = x
  close(c); m = "?"
  for (i = 2; i <= n; i++) {
    x = a[i]
    if (x == "-jar") { m = base(a[i + 1]); break }
    if (x == "-m" || x == "--module") { m = a[i + 1]; break }
    if (x ~ /^(-cp|-classpath|--class-path|-p|--module-path|--add-modules|--add-opens|--add-exports|--add-reads|--patch-module)$/) { i++; continue }
    if (x ~ /^[-@]/) continue
    m = x; break
  }
  if (length(m) > 60) m = "..." substr(m, length(m) - 56)
  return "java:" m
}
function host_cpu(   n, a, i, tot, idle, pct) {
  n = split(first_line("/proc/stat"), a, " "); tot = 0
  for (i = 2; i <= 9 && i <= n; i++) tot += a[i]
  idle = a[5] + a[6]
  pct = (ptot != "" && tot > ptot) ? sprintf("%.1f", 100 * (1 - (idle - pidle) / (tot - ptot))) : "null"
  ptot = tot; pidle = idle
  return pct
}
# One sample; emit=0 only primes the previous-value tables.
function sample(emit,   t, hc, c, pid, s, r, i, f, key, ticks, rss, hwm, l, kv, cpu, out, sep, seen, k) {
  t = last_t = now(); hc = host_cpu(); out = ""; sep = ""
  c = "pgrep -x \"mongod|java\""
  while ((c | getline pid) > 0) {
    s = first_line("/proc/" pid "/stat")
    if (s == "") continue
    # comm (field 2) may contain spaces or parentheses; the fields after the last ")" are fixed.
    r = s; while ((i = index(r, ")")) > 0) r = substr(r, i + 1)
    split(r, f, " ")
    key = pid ":" f[20]; ticks = f[12] + f[13]
    rss = ""; hwm = ""; s = "/proc/" pid "/status"
    while ((getline l < s) > 0) {
      split(l, kv, " ")
      if (kv[1] == "VmRSS:") rss = sprintf("%.1f", kv[2] / 1024)
      else if (kv[1] == "VmHWM:") hwm = sprintf("%.1f", kv[2] / 1024)
    }
    close(s)
    if (rss == "" || hwm == "") continue
    if (!(key in names)) {
      s = first_line("/proc/" pid "/comm")
      names[key] = (s == "java") ? java_main(pid) : s
      if (names[key] == "") { delete names[key]; continue }
    }
    cpu = (key in pticks && t > pt[key]) ? sprintf("%.1f", 100 * (ticks - pticks[key]) / hz / ((t - pt[key]) / 1000)) : "null"
    pticks[key] = ticks; pt[key] = t; seen[key] = 1
    out = out sep "{\"name\":" jstr(names[key]) ",\"pid\":" pid ",\"cpu_pct\":" cpu ",\"rss_mib\":" rss ",\"hwm_mib\":" hwm "}"
    sep = ","
  }
  close(c)
  for (k in pticks) if (!(k in seen)) { delete pticks[k]; delete pt[k]; delete names[k] }
  if (emit) { print "{\"t\":" t ",\"role\":" jstr(role) ",\"host_cpu_pct\":" hc ",\"procs\":[" out "]}"; fflush() }
}
BEGIN {
  n = 0; while ((getline l < "/proc/stat") > 0) if (l ~ /^cpu[0-9]/) n++
  close("/proc/stat")
  print "{\"t\":" now() ",\"role\":" jstr(role) ",\"vcpus\":" n ",\"clk_tck\":" hz "}"; fflush()
  sample(0)
  while (1) {
    # Sleep the rest of the interval so sampling work does not stretch it.
    d = interval - (now() - last_t) / 1000
    if (system("sleep " (d > 0.05 ? d : 0.05)) != 0) exit 1
    sample(1)
  }
}'
