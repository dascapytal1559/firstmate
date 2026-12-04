<!-- derived-from: docs/supervision-protocols/t3-thread.md sha256=62f88aadb62dd1ee4a14654ba5521640ea313b220f874146a1ca69c93d3215cb -->
# Running as a T3 Code thread: the always-loaded core

- A turn that a notification, a background wake or another agent's message started ends without the captain's alert sound.
  When such a turn ends with something AGENTS.md section 9 says reaches the captain immediately, call the T3 tool `t3_thread_update` once during that turn with `action: "alert_when_done"` and no `threadId`.
  Never call it for a `Captain, shipshape.` no-op or a routine supervision turn, and skip it when the tool's `action` list has no `alert_when_done`.
- A captain message whose second line reads `kept-thread: <thread-id>`, `needs-me-task: <task-id>` or `thread-action: ...` was sent from a worker's thread and never reached the worker: pipe the whole message into `bin/fm-t3-worker-reply.sh` (it reads stdin), which prints the task id and, for a thread action, a `thread-action:` line.
  Treat his words as captain input on that task: record an answer to one of its open calls through `captain-hold-lifecycle`, and otherwise act on them or pass them to the worker with `bin/fm-send.sh`.
- `thread-action: snoozed [until <time>]`: park the item with `bin/fm-tasks-axi.sh hold <id> --kind parked --reason "Snoozed in T3"`, adding `--until` the local date of that time; an item held for an open captain call keeps that hold and takes the date through `bin/fm-captain-hold.sh hold <id> --reason <its reason> --until <date>` instead.
  `thread-action: unsnoozed`: `bin/fm-tasks-axi.sh unhold <id>`, or re-hold a captain call without a date.
  When the reader exits 1 (no task records the thread), acknowledge without action.
