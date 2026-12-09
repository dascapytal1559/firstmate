# Suites known to fail on main

A suite listed here fails on the fork's `main` for the reason given, whatever change is under test.
A worker whose run shows one of these suites failing with the listed line records it as known and moves on, rather than re-running it on the code before its change to prove the failure is not its own.
On 2 December 2026 an upstream merge spent about half an hour re-proving the first two entries on the old code.

Add an entry only with the command and the output that show the suite failing on `main` before any change.
Remove an entry in the change that fixes its cause, and re-confirm the rest when one stops matching.

## Failing

### `tests/fm-test-run.test.sh`: the portable serial shard guard

Its first 26 checks pass, then the coverage guard refuses because a portable serial shard's packed timing hints exceed the 15-minute target.
The same guard runs on its own, without executing any suite:

```sh
bash bin/fm-test-run.sh --check-coverage
```

It exits 1 and prints:

```text
fm-test-run: coverage guard: a portable serial shard packs above the 900000ms target with more than one script
fm-test-run: refresh CI hints and rebalance or add shards; do not raise the job timeout: docs/fm-test-portable-shards.md
```

Confirmed on 2026-12-02 at `70854328` and `317302af` (the suite) and at `c3051fb5` (the command above).
It goes away when the CI hints are refreshed and the shards rebalanced, as [the portable shards notes](../fm-test-portable-shards.md) describe.

### `tests/fm-backend-herdr-smoke.test.sh`: no Herdr session

On a computer without a running default Herdr session, its lab guard refuses before it creates anything:

```text
not ok - could not prepare isolated Herdr lab session
fm-herdr-lab: missing fleet-state tripwire for 'fm-lab-backend-smoke-<pid>'; refusing destructive calls
```

Confirmed on 2026-12-02 at `70854328` and `317302af`, with `bash tests/fm-backend-herdr-smoke.test.sh` on a Mac with no Herdr session.
It passes only where a default Herdr session runs.

### `tests/fm-backlog-atomicity.test.sh`: teardown reads the test worker as busy

Run inside a T3 Code worker's session, its immediate-child-data case fails at cleanup, which reads the case's own freshly spawned worker as still in a turn:

```text
not ok - immediate-child-data teardown failed: REFUSED: task atomic-immediate-child-data-b2's worker is still running a turn (busy fm-spawn); nothing was stopped or removed
```

Confirmed on 2026-12-02 at `317302af` and at `e831ab8d`, with `bash tests/fm-backlog-atomicity.test.sh`; the cause is not yet diagnosed.

### `tests/fm-gate-refuse.test.sh`: no `tmux`

Its lab-socket case needs `tmux`, which this Mac does not have:

```text
not ok - tmux is required for the lab socket behavioral test
```

Confirmed on 2026-12-09 at `4295384a` and on 2026-12-10 at `11af996d`, with `bash bin/fm-test-run.sh tests/fm-gate-refuse.test.sh`.
It passes only where `tmux` is installed.

### `tests/fm-session-lock-ps-denied.test.sh`: macOS `ps` escapes control bytes differently

Its control-byte case compares the process provider's command line with `ps`'s, and on macOS the two escape a tab, newline and non-ASCII byte differently (`^I` against `\011`):

```text
not ok - control-byte routes disagree: provider '<pid>	<python3>	<python3> -c ... tab^Inewline^JhighM-CM-)', ps '<pid>	<python3>	<python3> -c ... tab\011newline\012highé'
```

Confirmed on 2026-12-09 at `4295384a` and on 2026-12-10 at `11af996d`, with `bash bin/fm-test-run.sh tests/fm-session-lock-ps-denied.test.sh`, and on upstream's `b9f97fa5` with the same line.

### `tests/fm-hermes-harness.test.sh`: fails on upstream's code too

Its blind-process-name case fails here on the fork and on upstream alike:

```text
not ok - NUL argv identity lost when names/ps args are blind
```

Confirmed on 2026-12-09 at `4295384a` and on 2026-12-10 at `11af996d`, with `bash bin/fm-test-run.sh tests/fm-hermes-harness.test.sh`, and on upstream's `b9f97fa5` with `bash tests/fm-hermes-harness.test.sh`; the cause is not yet diagnosed.

### `tests/fm-secondmate-safety.test.sh`: the fork's switch-on check refuses its ready report

Its home-isolation case runs `bin/fm-pr-check.sh` with a ready report that carries no `[switch-ons=...]` tag, which the fork's switch-on check requires:

```text
error: the ready report does not declare its switch-ons; append it again with `[switch-ons=none]` before its colon ...
not ok - fm-pr-check failed under FM_HOME
```

Confirmed on 2026-12-09 at `4295384a` and on 2026-12-10 at `11af996d`, with `bash bin/fm-test-run.sh tests/fm-secondmate-safety.test.sh` (the error line is the check's own output with the test's redirection removed).
It goes away when the test's ready report declares its switch-ons.

### `tests/fm-afk-launch.test.sh`: no Herdr session

Its Herdr end-to-end case cannot prepare a lab session without a running default Herdr session; its `tmux` and Rex cases skip:

```text
fm-herdr-lab: fleet-state tripwire requires exactly one running default session
not ok - herdr e2e: could not prepare isolated lab session
```

Confirmed on 2026-12-09 at `4295384a` and on 2026-12-10 at `11af996d`, with `bash bin/fm-test-run.sh tests/fm-afk-launch.test.sh`.
It passes only where a default Herdr session runs.

### `tests/fm-backend-autodetect-smoke.test.sh`: no Herdr session

Its lab guard refuses before it creates anything:

```text
fm-herdr-lab: fleet-state tripwire requires exactly one running default session
not ok - could not provision isolated Herdr lab session
```

Confirmed on 2026-12-09 at `4295384a` and on 2026-12-10 at `11af996d`, with `bash bin/fm-test-run.sh tests/fm-backend-autodetect-smoke.test.sh`.
It passes only where a default Herdr session runs.

## Intermittent

### `tests/fm-park.test.sh`: the detached start's process group

Its land-recovery check sometimes stops on bash's own job-control message from `bin/fm-park.sh`'s detached start (`set -m`, then a background `nohup`), printed when the child changes its process group before the parent's call lands:

```text
not ok - land-recovery: starting tick printed: <checkout>/bin/fm-park.sh: child setpgid (<pid> to <pid>): Operation not permitted
```

Seen once on 2026-12-02 at `73dba0a8`; it passed on the code before that merge and again on a rerun of the same code.
A rerun is the check: a failure that repeats is not this entry.
