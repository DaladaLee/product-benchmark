# Self-hosted Copy CDC benchmark

How much slower is Tapstate Copy at replaying a CDC backlog into MongoDB than a plain Java client writing the same
operations to the same target? This folder is an A/B test: both sides apply the same seeded backlog (half inserts,
half `$set` updates) to the same target state, and only the replay is timed. See [docs/method.md](docs/method.md).

## A and B

**A: direct writer.** One standalone Java process writes the backlog straight to the target. The write path is
[`Replay.java`](harness/src/main/java/copybench/Replay.java):

```sh
java -jar harness/target/copybench.jar direct --uri "$TARGET_URI" --db copybench --coll items \
  --seed 42 --initial 30000 --backlog 30000 --concurrency 4 --batch 1024 --out direct.json
```

**B: Tapstate Copy.** The backlog is written to the source while the pipeline is stopped; resuming Copy replays it
through SRS to the target. B is defined by [`tapstate/pipeline/copy.tap.yml`](tapstate/pipeline/copy.tap.yml)
(connections in `source.tap.yml` and `target.tap.yml` next to it):

```yaml
version: tapstate/v1
kind: pipeline
id: ${PIPE}
source: { id: ${SRC_ID}, srs: true, nodeConfig: { preImage: true } }
settings: {read_mode: snapshot_and_cdc}
serve:
  from: /.*/
  sync:
    - {id: output, source: ${TGT_ID}, write_mode: upsert, on_full_load: clear}
```

Everything else is harness: data generation, load / prewrite / verify, deployment, reset, sampling and results.

**Aligned between A and B:** write form (`$set` of the full document as an upsert on `_id`, ordered bulk writes);
writer parallelism 4; batch ceiling 1024 ops; `w: majority, j: true`. `run-copy.sh` asserts Copy's resolved
parallelism and batch equal these values.
**Deliberately not aligned:** how full Copy's batches actually get. A always sends full 1024-op batches; how many
operations Copy puts into each target command is part of Copy's efficiency and therefore part of the measured gap.

## Hosts and data flow

```mermaid
flowchart LR
  subgraph runtime[runtime node]
    CB[copybench]
    TS[Tapstate server]
  end
  SRC[(source mongod)]
  STORE[(store mongod: SRS + state)]
  TGT[(target mongod)]
  CB -- "A: direct replay (timed)" --> TGT
  CB -- "B: load + prewrite (untimed)" --> SRC
  SRC -- "B: change stream" --> TS
  TS <-- "B: SRS ring" --> STORE
  TS -- "B: upserts (timed until verify matches)" --> TGT
```

## Layout

| Folder | Role |
| --- | --- |
| `harness/` | copybench: the A writer (`direct`) and the shared harness commands (`load`, `prewrite`, `verify`). |
| `tapstate/` | B: pipeline YAML (`pipeline/`), server image build and on-prem install. |
| `rig/` | Harness scripts: shared parameters (`params.env`), one run per path, node reset, per-second sampling, the cluster runner and the results renderer. |
| `docs/` | Method: what is timed and why. |
| `results/` | Rendered result tables (`rig/fill_results.py` writes `results/<size>/README.md`). |

## Running

On the Bench Host, with a ready four-node bench Copy cluster and a built `harness/target/copybench.jar`:

```sh
sh rig/run-small-on-cluster.sh <env-id> a_small_1 b_small_1
python3 rig/fill_results.py --size small ~/copybench/results/<env-id>-a_small_1-b_small_1/{a_small_1,b_small_1}
```

The runner resets all nodes before each path, runs A (`rig/run-direct.sh`) and B (`rig/run-copy.sh`) on the
runtime node, samples every node once per second and pulls the run directories back. Parameters are in
[`rig/params.env`](rig/params.env).

## Status

Harness and run scripts are complete for the Small size (30,000 initial documents, 30,000 backlog ops). No results
are committed yet.
