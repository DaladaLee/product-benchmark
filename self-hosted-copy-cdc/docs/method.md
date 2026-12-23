# Method

How the data is generated, what each path does, how it is timed and why. The A/B framing and the folder layout are
in [../README.md](../README.md).

## Workload

`copybench` derives everything from one seed, so A and B replay exactly the same operations. Each run records the
trace's SHA-256 (`traceSha256`) to prove it.

| Choice | Why |
| --- | --- |
| Initial documents, then a backlog of operations | Copy is measured catching up on a fixed backlog, not on a live trickle. |
| Sizes: Small 30k + 30k, Medium 1M + 1M, Large 10M + 5M | Small checks the flow; Medium is the main comparison; Large shows scaling. |
| `_id` is a random-looking signed 64-bit integer (a bijection of the document index) | Writes spread over the whole `_id` index like real keys instead of appending at one end; keys are unique without keeping a key set in memory. |
| Each backlog op is an insert with probability 0.5, otherwise an update; inserts and updates interleave randomly | A realistic mixed change stream rather than separate insert and update phases. |
| An update picks a document uniformly among all that exist at that point, including ones inserted earlier in the backlog | About a third of the documents change, and about 6% change more than once, so the order of changes per key matters and is checked. |
| A document is about 1 KB: `_id`, `seq`, `group`, `note`, a random hex `payload` | The agreed document size. `seq` is the number of the last op that touched the document, which makes the final state checkable. |
| A source update sets only `seq` and `note` (`$set`) | A normal partial update; the change stream carries the full document to Copy (pre/post images enabled). |
| Every integer is Int64 | Tapstate writes integers as Int64, so both paths end with identical BSON and the check can compare types strictly. |
| Only the `_id` index; `w: majority, j: true` | The agreed indexes and durability, identical on both paths. |

## Procedure

Every run starts from a clean cluster: each MongoDB node's data directory is wiped and its replica set re-initialized,
Tapstate is reinstalled, and the OS page cache is dropped. Each node's reset check is saved with the run.

**A, direct write.** Load the initial documents into the target. `copybench direct` builds every request in memory,
has each worker ping the shared client pool, then replays the backlog to the target. Only the replay is timed.

**B, Copy with SRS.**

1. Load the initial documents into the source.
2. Apply the pipeline ([`../tapstate/pipeline/copy.tap.yml`](../tapstate/pipeline/copy.tap.yml), `srs: true`) and
   start it. Copy snapshots the source into the target and switches to change capture. When the target holds every
   initial document, the pipeline has its state: target data, source resume token and SRS ring.
3. Stop the pipeline and keep that state.
4. Write the backlog to the source. This builds the lag that Copy must replay. Writing it while the pipeline is stopped
   makes the backlog fixed and independent of how fast the source can be written.
5. Resume the same pipeline. Only the time from the resume to the last write reaching the target is measured.

## Timing

**A** times inside the writer with a monotonic clock: from the first request to the last acknowledgement.

**B** has no single writer to time, so `rig/run-copy.sh` takes the wall clock just before the resume call. The timer
stops at the first 100 ms poll where the target's `serverStatus` `opcounters.update` has grown by the backlog size,
because each backlog op reaches the target as one update statement. The counter is counted when the statement runs,
a few milliseconds before its journaled acknowledgement.

**Every poll during a timed phase is O(1).** It reads counters and never scans data. The full check runs only after
the timer, and it fails the run on any mismatch. That check compares document count, `sum(seq)` and 1,000 sampled
documents field by field.

The counter covers the whole target mongod, so nothing else may update the target during a run. A replayed op that is
counted twice would end the timer early; only the full check would catch it.
