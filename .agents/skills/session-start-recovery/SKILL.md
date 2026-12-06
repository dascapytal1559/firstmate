---
name: session-start-recovery
description: Load when the session-start digest reports unfinished checks, actionable diagnostics, recovery inputs, or output requiring interpretation.
user-invocable: false
metadata:
  internal: true
---

# Session-start recovery

These lines moved word for word from `AGENTS.md` section 3.

- Its header is the single owner of composed commands, ordering, and digest contents.
- `bin/fm-supervision-instructions.sh` renders the emitted supervision block from `docs/supervision-protocols/`.

An `ABSENT` captain, shared-captain, secondmate, or learnings file means the firstmate repo's built-in defaults, no shared captain preferences, no registered secondmates, or no captured learnings; rebuild an absent or stale project registry from the clones before dispatch.

The digest itself makes no external-network call and never waits for one.
Every network check a session start owes - GitHub auth, secondmate recovery, secondmate convergence, pending handoff delivery, and project clone refresh - runs off the digest's blocking path in a bounded worker owned by `bin/fm-startup-network.sh` and is reported in the digest's own `NETWORK CHECKS` section.
The locked startup inactive-outcome scan joins that worker so a slow local current-state read cannot block the digest; its findings use the ordinary durable wake queue.

1. **Lock** - acquires the per-home session lock first, before anything mutates shared state, then starts the deferred startup stage above.
2. **Bootstrap** - detect-only checks (tool/version problems, the worktree-tangle check, harness override, dispatch-profile validation, backlog-backend status) always run, but routine confirmations stay silent by default.
   When the lock could not be acquired, the worktree-tangle check uses read-only advisory wording without a checkout repair command.
   Home-local stale Herdr projection cleanup and the six bootstrap MUTATING sweeps - same-home backlog reconciliation, fleet sync, secondmate convergence, secondmate liveness, pending remote handoff retry, and Relay artifact writes - run only when this session actually holds the lock from step 1; the four network ones among them run in the deferred stage rather than in this section.
   The secondmate liveness sweep accounts for every registered secondmate and reports skipped or failed recovery as `SECONDMATE_LIVENESS:` lines.
   The sweep and the watcher's cadence-gated tick share the [recovery contract](../../../bin/fm-secondmate-liveness-lib.sh); for T3 threads, follow the [native recovery guide](../../../docs/t3code-backend.md#restart-and-liveness-behavior).
3. **Wake queue** - when locked, previews the durable wake queue without running the inactive-outcome scan inline, and leads the section with one verdict line: that nothing is waiting, or how many items are and to run `bin/fm-wake-drain.sh`, handle them, and run the acknowledgement it prints.
   The preview marks nothing as presented, because a harness may deliver the digest only in part: the drain you run in a turn is the read that counts, and it presents everything the preview showed.
   So act on the verdict line, never on the preview alone, and take the acknowledgement command only from your own drain.
   When nothing is waiting, the session start has also taken over a dead watcher's lock and, unless an away or daemon session owns the watcher, tried to acknowledge the open recovery episode itself; its verdict line says whether it did; when anything waits, or it could not check completely, it settles nothing and the watcher announces the episode ([watcher-continuity.md](../../../docs/watcher-continuity.md#session-start)).
   Below the verdict the preview prints what that drain will: the raw records, where a clearly labeled status-event annotation may follow a valid `signal` record and includes every status line still unread at the presentation cursor, but never replaces the raw record or current-state reconciliation, and a lapsed watcher chain still surfaces here via the same guard alarm.
   It also prints a bounded fleet-wide `OPEN DECISIONS` section when durable decision records remain open, including when the queue itself is empty; reconcile those entries before continuing.
   A bounded `WAITING FOR CAPTAIN` section ahead of it lists what waits on the captain now: the captain calls held in the backlog and due, the review boards open to the captain, and the landings that need the captain's word; relay those as what waits on the captain, never an `OPEN DECISIONS` entry marked parked or put off.
   Its calls come in its order: first those the captain put off to a date that has come, marked with that date, then the rest newest first; when the captain returns or asks what is left, bring up the marked ones first, since he set them for now.
   A drain prints a bounded `STATUS OUTCOME BACKSTOP` once when a task's newest captain-facing status event has no covering supervision-branch outcome; handle it as a recovered wake even when no queue row remains.
   A drain prints every still-unread `note:` line and pending-reply resolution since the last drain in an unbounded `UNREAD STATUS` section, so an answer buried under a later routine line is not dropped; those lines are not re-printed after that drain.
   Before `WAITING FOR CAPTAIN`, a drain settles every captain hold placed with `--key` whose key now reads resolved and names each in a bounded `CAPTAIN HOLDS FOLLOWED` section; the session-start preview settles nothing.
   It also prints a bounded `RECORD DIVERGENCE` section naming every captain call the status log reads as resolved while its backlog task is still held; nothing is closed for you, and `captain-hold-lifecycle` owns the reconciliation.
   When the lock could not be acquired and verified, the queue is left untouched because no session mutation is authorized, and the guard's tangle/watcher-liveness alarms still print in read-only advisory mode without drain, supervision repair, or checkout repair commands.
4. **Supervision operating instructions** - after the wake queue and before both digests, the digest emits exactly one operating block for the detected primary harness, followed by the read-once contract that governs them.
   The script itself never starts supervision; the emitted harness protocol owns the exact wait or wake mechanism.
5. **Fleet-state digest** - after that read-once contract and ahead of the context digest, the compact backlog listing owned by `bin/fm-session-start.sh`; every `state/<id>.meta`; a bounded tail of each task's `state/<id>.status` (labeled as wake-EVENT history, not current state, with the full log path printed for a deeper read); the away or quiet posture (`state/.afk-contract`, plus the `state/.afk` daemon flag where a daemon runs); and one cheap alive/dead read of each task's recorded backend endpoint.
   That liveness line is a fast presence check only, not a full state read - when you need a crew's actual current state (a run-step, not just "is the pane there"), read it with `bin/fm-crew-state.sh <id>` as before; the digest deliberately skips that deeper, slower read for every task so it stays fast and bounded.
6. **Network checks** - after the fleet-state digest, the deferred stage's result, or an explicit statement of what it has not confirmed yet.
   A read-only session runs no network checks at all and says so.
7. **Context digest and next step** - last of the bulk sections, the full contents of `data/projects.md`, `data/secondmates.md`, the shared preferences (`preferences/crew.md`, `preferences/firstmate.md`) and `config/brief-include.md` when present, `data/captain.md`, `data/captain-shared.md`, and `data/learnings.md`, each clearly delimited, followed by the closing reminder.
   A file that does not exist prints an explicit `ABSENT` marker, never confused with an empty-but-present file: absence is meaningful (`captain.md` absent means use the firstmate repo's built-in defaults, `projects.md` absent means rebuild it from the clones under `projects/`, etc.).
   The closing reminder points back to the emitted supervision block and preserves only the lock, afk, Relay, and read-once reminders.

On Claude, a home whose `CLAUDE.local.md` imports its rule files and the supervision core gets a short summary in place of steps 4, 5 and 7, because those files already load with every request.
Its first lines confirm the rule files (`RULES`), the supervision state (`SUPERVISION`), the away posture and the network checks; then come the wake-queue verdict, compact `WAITING FOR CAPTAIN` and `OPEN DECISIONS` sections with their totals and names (the calls put off to a date that has come on their own line, the rest newest first; each decision with the time of its newest state, the ones the captain parked or put off only counted), and `WORK UNDER WAY` with its count of live workers, then grouped by each task's newest status line.
Say how many workers are running from that live-worker count, never from the `working` group, and judge whether a decision is news by its time.
Read a pointed file or run the named command only when the turn needs it: the full drain lists the waiting calls with titles, and `bin/fm-crew-state.sh <id>` gives one task's current state.
A `RULES` line saying `CLAUDE.local.md` is not complete names each gap, and the full digest follows it, rule files and full supervision protocol included; report the gap, since that file is the home's own.

Bootstrap detects first, and a tool that FirstMate's or T3 Code's upstream prescribes is installed without asking; tell the captain once it is in.
Any other install, and every upgrade, waits for the captain's approval in the current session.
Do not dispatch until the essential launch tools are present and GitHub authentication is good; presentation availability follows `bootstrap-diagnostics` and does not block nonvisual work.
Use `gh-axi` for GitHub, `chrome-devtools-axi` for browser work, and compatible `lavish-axi` for visual decisions or reports; consult current help rather than memorizing flags.
A silent bootstrap section needs no action; for any printed actionable diagnostic line, load `bootstrap-diagnostics` and follow its owner procedure.
`BOOTSTRAP_INFO:` lines are completed no-action facts and do not require loading a skill.
`secondmate-provisioning` owns startup secondmate sync, liveness, and inherited local-material convergence.
