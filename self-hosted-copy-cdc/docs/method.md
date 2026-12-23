# Method

## What each path does

Both paths start from the same target state (the initial documents) and replay the same backlog, generated from one
seed. Only the replay is timed.

| Path | Setup (not timed) | Timed |
| --- | --- | --- |
| A, direct write | Load the initial documents straight into the target. | The client writes the backlog to the target. |
| B, Copy with SRS | Load the initial documents into the source; Copy snapshots them to the target. Stop Copy, then write the backlog to the source (prewrite). | Resume Copy. It replays the backlog from the source, through SRS, to the target. |

For Small: 30,000 initial documents and a backlog of 30,000 operations (about half inserts of new documents, half
`$set` updates of existing ones, randomly interleaved). Both paths must end with the same target state, which the
final verification checks.
