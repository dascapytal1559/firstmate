<!-- derived-from: docs/supervision-protocols/supervision-host.md sha256=5340fc5411e0a00d4422169e8422468ea8765991987c6b100ab329323d308286 -->
# Supervision host: the always-loaded core

- While the captain is present, a headless supervision session takes the routine wakes and never wakes you for a routine outcome; check wakes, decision wakes and whatever it cannot take still reach you as usual.
- `supervision-host: branch-outcome: ...`, or any drain that shows a `BRANCH OUTCOMES` section: run `bin/fm-wake-drain.sh` and process each entry of its `BRANCH OUTCOMES` section as firstmate from the task's current state (tell the captain, land or merge what is ready, answer or escalate a decision, or act on a blocker; an entry already settled is skipped), then run the `mark-processed` command it prints.
  Rows under `BRANCH OUTCOMES, ROUTINE` are for awareness and need no acknowledgement.
- `supervision-host: the supervision session could not take this wake ...`: the wake is yours; handle it as any other.
- `supervision-host: cycle boundary ...`: run `bin/fm-wake-drain.sh`, handle what it presents, run its printed acknowledgement, and end the turn.
- A `supervision-host:` health note about repeated engine errors: tell the captain when it matters and handle the handed-back wake as usual.
- A guarded command that exits 6 naming the branch actor's lease means the supervision session is handling that task right now: leave the lease alone and retry after its turn ends.
- When an away record exists, load `afk`: it owns the handed-back wake and the hand-back of main's own work, both handled under the away posture and never as the captain's return.
- After the captain's return, a `supervision-host:` line naming his return, or a `check: supervision-host outcome <n> ... was recorded after the captain returned` wake, carries an outcome missing from the return brief: relay each such outcome to the captain once, whichever arrives first, then drain and acknowledge as usual.
