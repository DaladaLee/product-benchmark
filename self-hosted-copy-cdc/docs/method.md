# Method

The A/B framing, what is aligned and the folder layout are in [../README.md](../README.md). This page covers what is
timed and how a run is checked.

## What each path does

Both paths start from the same target state (the initial documents) and replay the same backlog, generated from one
seed. Only the replay is timed.

| Path | Setup (not timed) | Timed |
| --- | --- | --- |
| A, direct write | Load the initial documents straight into the target. | `copybench direct` writes the backlog to the target as ordered full-document `$set` upserts. |
| B, Copy with SRS | Load the initial documents into the source; Copy snapshots them to the target. Stop Copy, then write the backlog to the source (prewrite, ordered client-level `bulkWrite`). | Resume Copy until `await-writes` sees the target's update counter grown by the backlog size. |

For Small: 30,000 initial documents and a backlog of 30,000 operations (about half inserts of new documents, half
`$set` updates of existing ones, randomly interleaved). Every integer field is Int64 on both paths. Both paths must
end with the same target state, which the final verification checks.

Every poll inside a timed phase is O(1) in data size. B's timer end is `copybench await-writes`: one `serverStatus`
every 100 ms (`POLL_MS`), stopping at the first poll where `opcounters.update` minus a baseline taken before the
resume reaches the backlog size (on B each backlog op is one update statement on the target). The full `verify`
(count, `sum(seq)`, sampled documents) scans the collection, so it runs only after the timer and fails the run on a
mismatch; `summary.json` notes when the counter was reached but the state is wrong. Limits: the counter covers the
whole target mongod, so nothing else may update it during the run, and an extra update (a replayed op counted twice)
ends the timer early, which only the untimed verification detects. The untimed snapshot wait uses
`estimatedDocumentCount` (collection metadata), not a counting scan.

## Run scripts

`rig/run-direct.sh LABEL` (A) and `rig/run-copy.sh LABEL` (B) take only a label; workload, writer shape, durability
and endpoints (`SOURCE_URI`, `STORE_URI`, `TARGET_URI`) come from `rig/params.env`, shared by both. Each writes
`summary.json`, the target's write counters around the replay and `phases.jsonl` (phase bounds for the per-second
samples). B also records the resolved plan parallelism (`plan.json`, asserted against `params.env`) and the store's
SRS ring bounds (`srs-evidence.json`). Before each path `rig/run-small-on-cluster.sh` resets every MongoDB node and
the Tapstate server and saves the reset verification next to the run.
