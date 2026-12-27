# Profiling a Copy run

Diagnostics run next to a B run (`rig/run-copy.sh`) to find where its replay time goes, and the analysis of what
they record. None of them changes the run; a profiler adds overhead, so runs with one locate time and are not timed.
Collectors write into an output directory on the host they run on (default `~/probe/<label>`); copy it back
afterwards. The shell scripts need what the harness hosts already have (Docker, sudo on the DB hosts); the Python
scripts need only the standard library.

## Collect

| Script | Host | What it records | Output |
| --- | --- | --- | --- |
| `asprof-replay.sh LABEL wall\|cpu` | runtime | async-profiler on the Tapstate server from its start for the replay to the end of the harness timer, per thread: wall clock every 20 ms or CPU every 10 ms; `/proc` thread snapshots at start and stop; wall only, three thread dumps 5 s apart | `prof.jfr`, `wall*.collapsed` or `cpu*.collapsed`, flame graph HTML, `start.tsv`, `stop.tsv`, `dump1..3.txt`, `times.txt` |
| `thread-snapshot.sh LABEL` | runtime | two snapshots of every server thread's `/proc/<jvm>/task/<tid>/stat` 10 s apart, 40 s into the replay | `t0.tsv`, `t1.tsv`, `times.txt` |
| `rate-probe.sh LABEL [SAMPLES]` | runtime | every 30 s: the pipeline's SRS read position, the SRS ring's tail sequence and the target's update counter | lines on stdout |
| `serverstatus-timeline.sh OUT_DIR ROLE MINUTES` | store or target | `serverStatus` every 500 ms: `opLatencies`, `transactions`, `opcounters`, WiredTiger log and transaction counters | `ss-<role>.jsonl` |
| `mongod-thread-top.sh OUT_FILE [SNAPSHOTS]` | store | `top -H` of mongod every 2 s | `OUT_FILE` |
| `store-profiler-enable.sh OUT_DIR` | store | turns on the store's profiler for write conflicts and every operation on the documents SRS append and trim share (`srs_log_bounds`, `workload_claims`, `srs_cdc_capabilities`, `srs_chains`, deletes of `srs_events`) | `enable.out` |
| `store-profiler-collect.sh OUT_DIR` | store | after the run: turns the profiler off and exports it | `profile.jsonl.gz`, `transactions-end.json` |
| `txn-cost.sh` | runtime, idle store | median time of one transaction of 690 documents of about 2 KB per write method (`$replaceWith` upsert as the SRS append writes, `replaceOne` upsert, insert) | lines on stdout |

`asprof-replay.sh` needs an unpacked async-profiler 4.x (`AP`); it attaches through `asprof` inside the server
container, whose JRE has no `jcmd`. `rate-probe.sh` and `txn-cost.sh` take `STORE_URI` and `TARGET_URI` as in
`rig/params.env` and run mongosh from the image pinned in `rig/pins.env`. Each script's header lists its options.

## Analyse

| Script | Input | Prints |
| --- | --- | --- |
| `wall_stages.py DIR` | `wall-runnable.collapsed`, `wall-sleeping.collapsed` | per Copy stage S1–S8 (threads mapped by name and, for Jet threads, by stack): runnable and sleeping share, top stack signatures |
| `store_write_time.py DIR` | `wall.collapsed` | seconds the SRS append threads (Hazelcast partition threads in `MongoSrsLogStore`) spend per Tapstate frame and MongoDB driver operation, waiting on the socket or on CPU |
| `cpu_stages.py CPU_COLLAPSED SECONDS` | `cpu.collapsed`, profiled seconds | JVM cores used, CPU share per stage, heaviest stacks |
| `serverstatus_delta.py SS_JSONL SUMMARY_JSON` | `ss-store.jsonl`, the run's `summary.json` | differences over the replay (readings nearest `startEpochMs` and `matchEpochMs`): transactions started, committed, aborted; updates, deletes; WiredTiger update conflicts; transaction busy share; aborts per 20 s |
| `mongod_thread_top.py TOP_FILE START END` | `mongod-thread-top.sh` output, replay start and end as `HH:MM:SS` | median and p90 %CPU of the busiest `conn*` thread, and the sum over all of them per snapshot |
| `store_profiler_table.py PROFILE_JSONL_GZ SUMMARY_JSON` | `profile.jsonl.gz`, the run's `summary.json` | write conflicts in the replay; updates by collection, `_id` prefix, update shape and outcome; conflicting claim and chain-root updates by field |

From `rate-probe.sh` lines, per window: captured events/s = change of the tail sequence / seconds, read events/s =
change of the read position / seconds, read lag = tail − read. CPU and memory per process over the replay come
from the harness's own sampler: `python3 rig/sample_summary.py <run dir> <run dir>/phases.jsonl`.

## Example

A Medium B run with a wall-clock profile, store counters and the store profiler; `<label>` is the run's label and
`<run dir>` its copied-back result directory:

```sh
# runtime, right after the run starts
AP=$HOME/async-profiler-4.6-linux-x64 setsid nohup sh profiling/asprof-replay.sh <label> wall > prof.out 2>&1 < /dev/null &
# store, once the run's node resets are done
setsid nohup sh profiling/serverstatus-timeline.sh ~/probe/<label> store 16 > /dev/null 2>&1 < /dev/null &
sh profiling/store-profiler-enable.sh ~/probe/<label>
# store, after the run
sh profiling/store-profiler-collect.sh ~/probe/<label>
# anywhere, with the probe directories copied back
python3 profiling/wall_stages.py runtime/probe/<label>
python3 profiling/store_write_time.py runtime/probe/<label>
python3 profiling/serverstatus_delta.py store/probe/<label>/ss-store.jsonl <run dir>/summary.json
python3 profiling/store_profiler_table.py store/probe/<label>/profile.jsonl.gz <run dir>/summary.json
```
