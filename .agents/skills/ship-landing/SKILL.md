---
name: ship-landing
description: Load when a ship reports a PR or ready branch, when deciding or monitoring landing, and before task cleanup.
user-invocable: false
metadata:
  internal: true
---

# Ship landing

## The selected delivery path

These lines moved word for word from `AGENTS.md` section 7, which keeps merge authority and the red-PR rule.

When no-mistakes is selected, no-mistakes alone owns review, fixes, tests, documentation, push, PR, and CI; otherwise follow the faster path without adding an independent reviewer.
Never hold work outside no-mistakes for a manual clean verdict, stack serial manual reviews, or infer authority for one from security, architecture, or risk alone.
`task-dispatch` owns when a separate review or audit is allowed and when fast-path risk escalates the no-mistakes question.
The path's worker, automated gates, and captain approval remain authoritative:

- **no-mistakes** runs the full pipeline through a PR, then waits for the configured merge authority.
- **direct-PR** has the worker push and open a PR without the no-mistakes pipeline, then waits for the configured merge authority.
- **local-only** has the worker stop with a clean ready branch, then waits for the configured merge authority before firstmate uses the guarded fast-forward merge path.

Without a current explicit captain instruction that states the concrete merge, the green default stands, and standing `yolo` cannot authorize a red merge; section 1 owns when such an instruction overrides a Firstmate-written standing rule within its exact scope.
When any wake reports a merged PR for a project cloned in this home, refresh that clone through the guarded fleet-sync path.

## Ready signals and merge monitoring

For PR-based ship tasks, the ready signal depends on mode: `no-mistakes` reports `done [at=<epoch>]: PR <url> checks green` after CI is green, while `direct-PR` reports `done [at=<epoch>]: PR <url>` after opening the PR, each only for a non-draft PR; a lane that deliberately holds a draft declares a wait instead, and `bin/fm-pr-check.sh` refuses to arm merge monitoring on a draft.
Run `bin/fm-pr-check.sh <id> <PR url>` with the URL copied from that ready signal or the resolved checks-green `fm-crew-state.sh` line - it records `pr=` and the forge's `pr_head=` when available in the task's meta and arms the watcher's merge poll, which also wakes the supervisor if the ready PR/MR later degrades (failing check, failed head pipeline, merge-train drop) so the worker can be steered to fix it.
With `config/pr-register-scan` present, the watcher can record ready task PRs during its check sweep, including replacing a named PR; see [`docs/configuration.md`](../../../docs/configuration.md#pr-registration-scan-configpr-register-scan) for the full rule. Handle a `check: pr-register:` notification as you would the same result from a manual run.
`bin/fm-dod-lib.sh` owns the named-head gate on that ready signal: a ship `done:` whose named head exists only in the worker's disposable copy is not ready (`bin/fm-crew-state.sh` reports blocked, `bin/fm-pr-check.sh` refuses to register, and a secondmate does not publish that done upstream).
Of those readers only `bin/fm-pr-check.sh` fetches the copy's remotes before it decides, and a no-mistakes pipeline pushes from its own clone, so a no-mistakes ready signal can read blocked until that registration has run: register it before steering.
A refusal that says it could not refresh a remote decided on the last-known refs, so retry it once that remote is reachable.
Otherwise that blocked reading is the gate working, not a stuck worker, so steer the worker on the commit the refusal names rather than waiting.
Every ship ready report also carries a `[switch-ons=...]` tag naming the rule-file changes its worker proposed under `data/<id>/private/`, or `none`, and reads blocked without it like the named-head gate; [`bin/fm-switch-on-lib.sh`](../../../bin/fm-switch-on-lib.sh) owns the tag, the proposal format, and what applied means.
Apply every switch-on the ready report names in the landing turn, before the landing command (in a home with a rules runbook, through its intake), because `bin/fm-merge-local.sh`, `bin/fm-pr-merge.sh`, and `bin/fm-reviewed-line.sh land` refuse while one is unapplied, naming each and the command to run again.
A `forge=external` task reports `done [at=<epoch>]: review <url> uploaded for review` instead: run `bin/fm-review-check.sh <id> <review url>` rather than `bin/fm-pr-check.sh`, which arms no merge watch, then always escalate the review URL to the captain whatever the yolo setting, because firstmate can neither observe nor perform its approval or merge.
A direct-PR worker pushes that commit to its PR branch, and a local-only worker commits it on its ship branch.
A no-mistakes worker re-validates it with /no-mistakes so the pipeline stays the one publisher; it never pushes from its copy.
In no-mistakes mode the earlier `done [at=<epoch>]: {summary}` is the pipeline handoff and is not gated.
A `local-only` task reports `done [at=<epoch>]: ready in branch <branch> at <commit id>`, and `bin/fm-merge-local.sh <id>` lands exactly the commit its newest such report names, which is the commit `bin/fm-review-diff.sh <id>` shows: with `yolo` off pass the commit the captain approved as `--expected-head`, and when a report names no commit, or the commit to land has changed, have the worker append a fresh report rather than changing any record yourself ([`bin/fm-merge-local.sh`](../../../bin/fm-merge-local.sh) and its `--help` own the rest).
Tell the captain the PR's full `https://...` URL copied from the worker's ready line, the resolved checks-green crew-state line, or the task's `pr=` metadata, a concise outcome summary, and the no-mistakes risk level when applicable.
A captain instruction to merge is explicit authority; `yolo` is the only standing routine merge authority.
For any custom `state/<id>.check.sh` you write yourself, keep it an ordinary single-link mode-`0700` file, print one line only when firstmate should wake, print nothing otherwise, finish before `FM_CHECK_TIMEOUT`, then bind its current bytes with `bin/fm-check-register.sh <id>` before the watcher may execute it.
Retire a custom check only through `bin/fm-check-unregister.sh <id>` (or `bin/fm-teardown.sh` for a spawned task); never hand-compose an `rm` with `$STATE`/`$ID`.

The watcher owns teardown of a merged lane whose merge poll is armed, including a PR merged through `bin/fm-pr-merge.sh`, when the lane is parked or its home has `config/auto-land` ([`docs/configuration.md`](../../../docs/configuration.md#park-on-review)). Otherwise, firstmate tears it down after landing is confirmed.
A lane parked on review (`bin/fm-park.sh`) has no agent and relaunches itself on review activity; `bin/fm-park.sh park <id>` parks one clean lane on request and `bin/fm-park.sh resume <id> --trigger <text>` relaunches one by hand.

Tear down any other ship task only after landing is confirmed.
Every landing, a merged PR once its clone is refreshed and a reviewed-line landing included, is followed by `bin/fm-go-live.sh run <project>` ([its header](../../../bin/fm-go-live.sh) owns the steps and exit codes); `bin/fm-go-live.sh status` lists what is landed but not live.
A cleanup refusal because the project is not live at the task's commit is a wait for that go-live, or for `bin/fm-go-live.sh not-live` with a reason the captain or the project's rules give, never an obstacle to bypass.
A teardown refusal for uncommitted or unlanded work is a stop-and-investigate result, never an obstacle to bypass.
A teardown that defers because the worker is still working (exit 5) is a wait instead: the worker is finishing a step, so retry at the next wake for that task ([`bin/fm-teardown.sh`](../../../bin/fm-teardown.sh) owns the rule).
A teardown held by processes the worker left running (exit 7) stopped nothing and names each one: wait while any is still doing work, and only once they are established as leftovers run the `--stop-leftovers <token>` command the refusal printed.
Never force teardown without explicit discard authority.
After successful teardown, record completion, retain only the configured recent Done history, and re-evaluate queued work whose blockers and time gates have cleared.

A secondmate is persistent and an empty queue is healthy.
Retire one only on an explicit captain or main-firstmate decision, after loading `secondmate-provisioning`; its home must contain no work under way, and forced discard still requires explicit captain authority.
