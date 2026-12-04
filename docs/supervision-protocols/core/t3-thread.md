<!-- derived-from: docs/supervision-protocols/t3-thread.md sha256=5b9815d397148c6c9abd62287dea27052734cabf0e3149c42c974456e0988032 -->
# Running as a T3 Code thread: the always-loaded core

- A turn that a notification, a background wake or another agent's message started ends without the captain's alert sound.
  When such a turn ends with something AGENTS.md section 9 says reaches the captain immediately, call the T3 tool `t3_thread_update` once during that turn with `action: "alert_when_done"` and no `threadId`.
  Never call it for a `Captain, shipshape.` no-op or a routine supervision turn, and skip it when the tool's `action` list has no `alert_when_done`.
- A captain message whose second line reads `kept-thread: <thread-id>`, `needs-me-task: <task-id>` or `thread-action: ...` was sent from a worker's thread and never reached the worker: pipe the whole message into `bin/fm-t3-worker-reply.sh` (it reads stdin), which prints the task id and, for a thread action, a `thread-action:` line.
  Treat his words as captain input on that task: record an answer to one of its open calls through `captain-hold-lifecycle`, and otherwise act on them or pass them to the worker with `bin/fm-send.sh`.
- `thread-action: snoozed` with no time: `bin/fm-parked-pile.sh park <id> --words "Snoozed in T3"`, never dated.
  `thread-action: snoozed until <time>` schedules it to the local date of that time: an open captain call through `bin/fm-captain-hold.sh hold <id> --reason <its reason> --until <date>`, other work through `bin/fm-tasks-axi.sh hold <id> --kind future --reason "Snoozed in T3" --until <date>`.
  `thread-action: unsnoozed`: `bin/fm-parked-pile.sh unpark <id>` for a park; otherwise re-hold a captain call without a date, or `bin/fm-tasks-axi.sh unhold <id>`.
  When the reader exits 1 (no task records the thread), acknowledge without action.
