# Profiling a Copy run

Diagnostics run next to a B run (`rig/run-copy.sh`) to find where its replay time goes, the analysis of what they
record, the builds of patched server images and the queues that ran a profile's runs. No collector changes the run;
a profiler adds overhead, so runs with one locate time and are not timed.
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
| `wall_stages.py DIR SUMMARY_JSON` | `wall-runnable.collapsed`, `wall-sleeping.collapsed`, the run's `summary.json` | per Copy stage S1–S8 and the consumer checkpoint (threads mapped by name and, for Jet threads, by stack): runnable and sleeping share, top stack signatures, and each thread's busy share: runnable or in a MongoDB socket read or write, 20 ms per sample, as a share of the replay (`startEpochMs` to `matchEpochMs`) |
| `store_write_time.py DIR` | `wall.collapsed` | seconds the SRS append threads (Hazelcast partition threads in `MongoSrsLogStore`) spend per Tapstate frame and MongoDB driver operation, waiting on the socket or on CPU |
| `cpu_stages.py CPU_COLLAPSED SECONDS` | `cpu.collapsed`, profiled seconds | JVM cores used, CPU share per stage, heaviest stacks |
| `serverstatus_delta.py SS_JSONL SUMMARY_JSON` | `ss-store.jsonl`, the run's `summary.json` | differences over the replay (readings nearest `startEpochMs` and `matchEpochMs`): transactions started, committed, aborted; updates, deletes; WiredTiger update conflicts; transaction busy share; aborts per 20 s |
| `mongod_thread_top.py TOP_FILE START END` | `mongod-thread-top.sh` output, replay start and end as `HH:MM:SS` | median and p90 %CPU of the busiest `conn*` thread, and the sum over all of them per snapshot |
| `store_profiler_table.py PROFILE_JSONL_GZ SUMMARY_JSON` | `profile.jsonl.gz`, the run's `summary.json` | write conflicts in the replay; updates by collection, `_id` prefix, update shape and outcome; conflicting claim and chain-root updates by field; append batches (one per committed `$max largestSequence`, sized by the step from the previous one): count, mean size, share at the largest size |
| `cpu_seconds.py RUN_DIR...` | the run's `summary.json` and `sample-*.jsonl` | CPU-seconds per process over the replay: each sample's rate times its interval, summed over the samples from `startEpochMs` to `matchEpochMs` |

From `rate-probe.sh` lines, per window: captured events/s = change of the tail sequence / seconds, read events/s =
change of the read position / seconds, read lag = tail − read. CPU percentiles and memory per process over the
replay come from the harness's own sampler: `python3 rig/sample_summary.py <run dir> <run dir>/phases.jsonl`.

## Patched server images

Both scripts run on a host with Docker and the base image (the runtime host). They take the tapstate sources of one
commit in `SRC_DIR` (for example `git -C <checkout> archive <commit> <paths> | tar x -C <dir>`), compile them with
javac 21 against the image's own classes and jars, replace only classes inside the image's `tapstate.jar`, and
label the new image `io.tapstate.benchmark.patched-commit=<commit>` (see Running in the top-level README); the base
revision label that `rig/run-on-cluster.sh` checks stays.

| Script | Replaces |
| --- | --- |
| `patch-image-classes.sh BASE_IMAGE NEW_TAG COMMIT SOURCE...` | the classes of each source file, compiled together, in its module's jar |
| `patch-image-module.sh BASE_IMAGE NEW_TAG COMMIT MODULE_DIR` | every class of one module, compiled against the image's other jars, in that module's jar |

The images of the Copy profile, each from `copybench/tapstate:1b8c0e08` and a commit of the DaladaLee/tapstate fork.
They were built by these steps with the sources sent inline and without the patched-commit label.

| Image | Script | Commit | Sources |
| --- | --- | --- | --- |
| `-diag1` | classes | `7ac8fec81835930ec96bc81b2cb13746870117d4` | `runtime/srs/src/main/java/io/tapstate/runtime/srs/NativeSrsCaptureRunUnit.java` |
| `-diag2` | classes | `b8dc9916a5d4aa1140d748e53d44458da981a3ca` | that and `adapters/adapter-pdk/src/main/java/io/tapstate/adapters/pdk/PdkCapturePort.java` |
| `-diag4` | classes | `9cd1589dd081494462e98b1b4a7d036af634f179` | those and `adapters/adapter-mongo-store/src/main/java/io/tapstate/adapters/mongostore/MongoSrsLogStore.java` |
| `-diag5` | classes | `44bd4c38b6a62682e37e46284a16df50a1205550` | the same three |
| `-split` | module | `1b14f236cb82a1d21026ddd8f9a0ce9b03f54a91` | `adapters/adapter-mongo-store` |

## Run queues

`queues/` holds the Bench Host scripts that ran a profile's runs one after another with `rig/run-on-cluster.sh`;
each header lists its runs, image and JVM options. They append progress to a queue log under
`~/copybench/results` and keep the lease.

| Script | Cluster | Runs |
| --- | --- | --- |
| `trim-page-ab.sh ENV_ID` | a ready one | c1, f2, c2, f3: diag 4, default trim page against 100,000 |
| `trim-publish-last.sh ENV_ID` | the same, after the previous | e5, e6: diag 5, with the store's `serverStatus` timeline |
| `trim-page-profile.sh ENV_ID` | the same, after the previous | p1: diag 4, page 100,000, wall-clock profile and store timeline |
| `write-conflict-profile.sh` | leases one | wc1: unmodified image, store profiler |
| `split-ab.sh` | leases one | builds `-split`; k1, s1, k2, s2, k3, s3 alternating unmodified and split, then wc2 with the store profiler |
| `direct-writer.sh` | `split-ab.sh`'s, after it | d1, d2, d3: path A only |

`trim-publish-last.sh` and `trim-page-profile.sh` start collectors that run detached, so they expect a copy of
`profiling/` on the nodes (`NODE_PROFILING`, default `~/profiling`); `write-conflict-profile.sh` and `split-ab.sh`
send the scripts they need over `bench ssh`.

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
python3 profiling/wall_stages.py runtime/probe/<label> <run dir>/summary.json
python3 profiling/store_write_time.py runtime/probe/<label>
python3 profiling/serverstatus_delta.py store/probe/<label>/ss-store.jsonl <run dir>/summary.json
python3 profiling/store_profiler_table.py store/probe/<label>/profile.jsonl.gz <run dir>/summary.json
```
