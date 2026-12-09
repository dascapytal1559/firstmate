#!/usr/bin/env bash
# fm-session-start.sh - one command for the whole session start.
#
# Collapses AGENTS.md sections 3 (bootstrap) and 5 (recovery) into ONE script
# producing ONE ordered digest, so a session starts in one or two turns
# instead of the six-plus separate reads the old docs required: run
# fm-bootstrap.sh, then separately read data/projects.md, data/secondmates.md,
# data/captain.md, data/captain-shared.md, data/learnings.md, then run
# fm-lock.sh, fm-wake-drain.sh, then read data/backlog.md, every state/*.meta,
# and every state/*.status.
# Every one of those reads is UNCONDITIONAL at every session start, so they
# belong in a script, not in N agent turns.
#
# COMPOSITION, NOT DUPLICATION: this script calls fm-lock.sh, fm-bootstrap.sh,
# fm-wake-drain.sh, and fm-startup-network.sh as real subprocesses and prints
# their real output. It never re-implements their logic; all
# sequencing/formatting logic added here stays local to this file. Those four
# scripts remain fully working
# standalone with unchanged default behavior - other flows (fm-bootstrap.sh
# install <tools> after consent, /updatefirstmate, the afk daemon, existing
# tests) still call them directly. The one seam this script needed -
# bootstrap running its detect-only diagnostics without its six mutating
# sweeps - is an opt-in FM_BOOTSTRAP_DETECT_ONLY=1 flag on fm-bootstrap.sh
# itself (default unset/0 = unchanged behavior), not a fork.
#
# ORDERING, and why LOCK now runs before BOOTSTRAP (the old AGENTS.md order
# was bootstrap-then-lock):
#
#   1. lock          - acquire the per-home session lock FIRST, before any
#                       mutating step runs.
#   1b. home role    - the resolved firstmate-repository role line
#                      (bin/fm-role.sh report), purely local, no network.
#   2. bootstrap      - home-local stale Herdr projection cleanup runs only
#                       when this session actually holds the lock. Detect-only
#                       diagnostics always run. Bootstrap's six MUTATING sweeps
#                       (same-home backlog reconciliation,
#                       secondmate convergence, secondmate liveness, pending remote
#                       handoff retry, X-mode artifact writes, fleet sync) also run only when
#                       locked; the four network sweeps run in the deferred
#                       stage rather than this synchronous bootstrap section.
#   3. wake-queue     - previews the durable wake queue and settles a start
#                       that is provably empty, so it only runs when locked
#                       (WAKE QUEUE below owns the rule). The local bounded
#                       inactive-outcome startup scan runs in the deferred worker.
#                       First, on every harness and away posture, it seeds the
#                       outcome store's display tail copy when that is absent
#                       (bin/fm-branch-outcome.sh seed-tail). Last, in a home
#                       signed in to T3 Code, it runs the bounded T3 restart
#                       recovery (bin/fm-t3-restart.sh recover), whose calls
#                       reach only the configured T3 server.
#   4. supervision-instructions - the one emitted operating block for the
#                       detected primary harness.
#   5. read-once contract - the do-not-re-read contract covering every source
#                       represented by the two digests below.
#   6. fleet digest   - a compact data/backlog.md identity/metadata listing,
#                       every state/*.meta, a bounded state/*.status tail,
#                       the away posture (state/.afk-contract and the legacy
#                       state/.afk daemon flag), one line naming any
#                       reset carve-outs (bin/fm-reset-carve-out.sh
#                       digest), and a cheap per-task
#                       endpoint-liveness read, each bounded and crash-
#                       isolated so one task's read can never abort the
#                       digest: read-only, always runs. The per-task reads
#                       run serially, so with a wedged backend the stage's
#                       ceiling is tasks x the per-read bound
#                       (FM_SESSION_START_ENDPOINT_TIMEOUT, default 10s) and
#                       can itself reach the digest's runtime bound.
#   7. network checks - the result of the deferred network stage started back at
#                       step 1, harvested WITHOUT waiting for it.
#   7b. previous dialog - a pointer at where the session before this one's
#                       dialog is saved (the dialog mirror), with a command
#                       that prints its newest entries, for a first captain
#                       message that answers or cites something it does not
#                       quote. Never the dialog itself. Present only when
#                       bin/fm-host-mirror.sh `previous` names an earlier
#                       session (that command owns when there is one), and
#                       absent after a compaction, whose summary carries its
#                       own.
#   8. context digest - data/projects.md, data/secondmates.md, the code root's
#                       shared preferences (preferences/crew.md and
#                       preferences/firstmate.md) and this home's
#                       config/brief-include.md when they exist,
#                       data/captain.md, data/captain-shared.md,
#                       data/learnings.md: read-only, always safe, always runs.
#                       The private files win over the shared preferences.
#                       With config/pr-follow
#                       present, one line then points to the follow rules
#                       in docs/configuration.md.
#   9. closing reminder - prints the context-specific watcher next step; this
#                       script points back to the emitted harness supervision
#                       block and deliberately never arms the watcher itself.
#
# Those eleven names are also the runtime-bound stage list below (the summary
# has its own, SESSION_START_SUMMARY_STAGES), so a truncated
# startup can name exactly which of them never ran - and the parent banners
# EVERY nonzero child exit, not only the bound: a child that dies or is killed
# mid-stage must never truncate the digest silently.
#
# NO NETWORK ON THE BLOCKING PATH. This digest runs on a session-open hook that
# blocks session initialization, so anything it waits for is time the captain
# waits before the first turn - and every external-network call it used to make
# was individually unbounded. One unreachable remote secondmate could burn the
# entire FM_SESSION_START_TIMEOUT and truncate the digest, so a slow network
# could cost the work queue itself.
# So no step between here and the last line below makes an external-network
# call. The five that did - `gh auth status`, secondmate liveness, secondmate
# convergence, pending remote handoff delivery, and the fleet-sync fetch - are
# started as one detached bounded worker right after the lock (step 1) and
# harvested at step 7 without ever blocking on it. The bounded inactive-outcome
# startup scan joins that worker because its local current-state reads can also
# be slow. bin/fm-startup-network.sh owns that stage and its safety argument;
# bin/fm-bootstrap.sh and bin/fm-inactive-reconcile.sh remain the owners of the
# work itself and still run it.
# The digest is therefore composed from bounded local reads and local
# subprocesses only, while slow network or inactive-state reconciliation delays
# a reported check rather than startup.
# What this deliberately trades: on a slow network the digest prints "IN
# PROGRESS" and names exactly which checks are not yet confirmed, instead of
# waiting for them. It never reports an unconfirmed check as passed.
#
# ORDERING, and why FLEET STATE now runs before CONTEXT: this digest is
# delivered through a harness that truncates an oversized payload from the TAIL,
# and it has really been truncated in practice - a 70KB digest arrived as lines
# 1-435 of 578, cutting off eight lines before the live-task inventory. What a
# truncated tail drops must therefore be the CHEAPEST thing to lose. Curated
# memory is stable session to session, is already governed by a captain-set
# budget (config/startup-memory-budget), and is recoverable with one targeted
# read; live fleet identity - which tasks exist, their windows, worktrees,
# backends, and endpoint liveness - changes every session and is exactly what
# recovery depends on. So fleet state goes first and the memory files absorb the
# truncation. The read-once contract moves ahead of both for the same reason: a
# contract that only arrives after the payload it governs is the first thing a
# truncated digest loses, and it carries the truncation caveat that keeps it
# honest when a stage below it never ran.
# The LOCK/BOOTSTRAP/WAKE-QUEUE safety preamble keeps its order: it establishes
# mutation authority and this turn's work queue before anything else is read.
#
# On a Pi primary, the supervision-block step also checks whether Pi's two
# tracked primary extensions are loaded and prints a PI_WATCH_EXTENSION
# reminder line when one is missing.
#
# Why lock first: the old documented order (bootstrap, THEN lock) let a
# SECOND concurrent session run bootstrap's mutating sweeps - converging
# secondmate homes, retrying pending handoff outboxes and receiver wakes, writing
# X-mode artifacts, and fetching or fast-forwarding every project clone - before
# ever discovering another session already holds the lock. Two sessions racing
# those sweeps is exactly the hazard the lock exists to prevent, so locking first closes the
# hole outright: only the session that actually wins the lock ever touches
# shared mutable state.
#
# The tradeoff this ordering accepts: a refused (read-only) session must not
# go dark. So on refusal, bootstrap still runs (in FM_BOOTSTRAP_DETECT_ONLY=1
# mode) for its local read-only detect lines - missing tools, the worktree-tangle
# check, the harness override, crew-dispatch validation, tasks-axi and quota-axi
# tool checks, and tasks-axi availability - none of which mutate shared state
# and all of which are safe to compute without verified lock ownership.
# It deliberately skips the network-only GitHub-auth probe because a read-only
# session has no dispatch, spawn, steer, or merge action for that verdict to gate.
# Only projection cleanup, the six bootstrap mutating sweeps, and wake-queue
# presentation are skipped.
# The context and fleet-state digests
# below are always read-only, so they run unconditionally in both modes.
#
# WAKE QUEUE: this digest is delivered through a harness that may show the
# model only its head (Claude: about 2,000 characters), so its read of the queue
# must neither count as presenting anything nor be the only thing that retires a
# watcher-downtime episode. The drain firstmate runs in a turn is the read that
# counts (bin/fm-wake-drain.sh owns --preview; docs/watcher-continuity.md
# "Session start" owns the recovery contract). On the locked path this stage:
#   - takes over the watcher singleton when its recorded holder is dead, through
#     the same guarded acquire a starting watcher uses, which publishes that
#     downtime, and releases it at once. A live holder is never touched. Without
#     this the episode would not exist until the first watcher after this turn
#     stole the lock, and that watcher would announce it whatever is queued.
#   - previews the queue, which takes no receipt.
#   - prints one verdict as the section's first line: that nothing is waiting,
#     or how many items are and to run bin/fm-wake-drain.sh, handle them, and
#     run the acknowledgement it prints. AGENTS.md section 8 and the T3 Code
#     fork's session note rely on that line's two meanings.
#   - acknowledges the open recovery episode itself (--ack-through 0) only when
#     the preview read every section and found no queued wake, unusable queue
#     row, unread status line, backstop line, unprocessed captain outcome, or unacknowledged inbox note,
#     and neither an away record nor the daemon flag exists. With nothing
#     queued, that acknowledgement can remove no row, and it retires the
#     episode only while the queue is still empty. An unusable row is left for
#     the turn's drain, whose retirement of it is the row's one report. Every
#     other case settles nothing, so the first watcher announces as before.
# The read-only path runs none of it.
#
# BACKLOG DIGEST: the startup listing is a RECOVERY input, not a reporting
# surface, so it carries what this turn can act on and nothing else.
#   - `done` rows are never listed. Retained completion history belongs to the
#     reporting surfaces (bin/fm-bearings-snapshot.sh, /ahoy), and at startup it
#     is pure weight - 10 done rows cost 3.3KB in an observed main-home digest.
#   - Every in-flight, held, and blocked row is listed IN FULL, with its
#     hold_kind/hold_reason and blocked_by. Those are the rows AGENTS.md
#     sections 7 and 10 make actionable at startup, so they are never bounded
#     away. The one exception is the captain's parked pile: both renderers
#     leave a parked row out and count the whole pile once (docs/configuration.md
#     "Parked"; fm_tasks_axi_list_without_parked).
#   - Only the plain queued (dispatchable-now) listing is bounded, by
#     FM_SESSION_START_QUEUED_LIMIT, default 20. Anything it omits is disclosed
#     with an exact remainder count and the command that shows the rest, so a
#     deep queue costs a counter rather than kilobytes.
#     (This replaces FM_SESSION_START_BACKLOG_LIMIT, which bounded the whole
#     listing indiscriminately and so could drop a held or blocked row.)
# When compatible tasks-axi is selected and available, the shared tasks-axi
# backend probe remains the compatibility owner and this script asks
# `tasks-axi list` for the compact identity fields plus blocked_by, hold_kind,
# and hold_reason, never body. The groups are the tool's own filters
# (`--state in_flight`, `--state held`, `--state queued --blocked`, and
# `tasks-axi ready`), so this script never reimplements task state; the groups
# can overlap, because an in-flight item that is also held appears under both.
# Ideas are not dispatchable, so both renderers leave them out of the ready rows
# and say how many (docs/configuration.md "Ideas"); the tasks-axi renderer also
# leaves out a parked row that a date written around the pile made ready
# (fm_tasks_axi_list_without_parked ids).
# When manual mode is selected, or tasks-axi is unavailable or incompatible,
# this script prints only backlog section headings and item title lines, so
# title-line hold and blocked-by metadata remain visible while indented bodies
# stay out of the startup digest; the same never-bound-a-held-or-blocked-row
# rule applies, recognized there from the title line's own hold/blocked-by
# markers.
# Full bodies are targeted follow-up only: `bin/fm-tasks-axi.sh show <id> --full` when
# compatible tasks-axi is available, or `data/backlog.md` when the file body is
# truly needed.
#
# STATUS TAILS: FM_SESSION_START_STATUS_TAIL bounds how many lines each task's
# tail prints, and bin/fm-line-cap-lib.sh bounds how long each of those lines
# may be. Both bounds are safe because the section prints every task's full
# status log path, and AGENTS.md section 8 treats a status line as a wake EVENT
# rather than current state - bin/fm-crew-state.sh owns current state.
#
# RUNTIME BOUND: the digest is now executed through a native session-open
# adapter (see bin/fm-sessionstart-run.sh), which blocks either hook-driven
# session initialization or Pi's first provider preflight while it runs, so an
# unbounded digest is no longer merely slow - it can strand a whole session or
# first turn behind one hung subprocess. Every remaining step is local, but
# local is not the same as bounded: tool version probes and the backlog
# listing are unbounded subprocesses, while each per-task endpoint read runs
# in its own crash-isolated child under FM_SESSION_START_ENDPOINT_TIMEOUT
# (default 10s). So the whole digest still runs as ONE bounded child of this
# script (FM_SESSION_START_TIMEOUT, default 120s). The deferred network stage
# deliberately sits OUTSIDE that bound,
# in its own process group under its own aggregate deadline, so a truncated
# digest neither waits for it nor orphans it unbounded. The
# child writes the digest straight to this script's stdout, so everything it
# emitted before the child stopped is already delivered; the parent then prints
# a loud STARTUP TRUNCATED banner on ANY nonzero child exit - the runtime bound
# or an unexpected child death, named with its exit status - naming the stage
# that did not finish and the sections that were therefore never emitted, and
# still exits 0. The child
# records its progress in FM_SESSION_START_STAGE_FILE, which is also the flag
# that tells a child it is the child - the parent never recurses.
# Hosts without timeout, gtimeout, or perl use the shared pure-Bash watchdog, so
# the digest never runs without the same hard bound and process-group cleanup.
#
# SUMMARY: on a Claude primary whose code root holds CLAUDE.local.md, the rule
# files and the supervision core already load with every request, because that
# file imports them (bin/fm-claude-local-lib.sh reads its imports). So the
# digest first checks that it really does: every import exists, every rule file
# this home has (data/captain.md, data/captain-shared.md, preferences/firstmate.md,
# preferences/crew.md, data/learnings.md) is imported, and so is every core file
# bin/fm-supervision-instructions.sh --core-files names for this session, and
# when an import lies outside the code root, Claude's own config records the
# captain's yes to loading external imports for that project
# (fm_claude_external_imports_approved), since Claude loads none without it. The
# check runs right after the lock, before anything prints, so a failed check
# gets the full digest from its first line. One RULES line reports the result.
# When all of it holds, a short summary replaces the full digest. The lines a
# session relies on come first, inside the head a harness shows (Claude: about
# 2,000 characters): lock, role, RULES, the wake-queue verdict, the SUPERVISION
# state line (fm-supervision-instructions.sh --state-line), the away posture,
# the reset carve-out line (print_carve_outs) and the network checks. Then
# what waits (bootstrap diagnostics, T3 restart recovery, and
# fm-wake-drain.sh --preview --compact: the waiting list's totals
# and names, and each open decision the captain has not parked or put off at its newest
# state with the time of that state, then, as a trial to 13 Dec 2026, his
# answers of the last 24 hours: print_recent_answers), the count of live workers and the work
# under way grouped by each task's newest status line with dead endpoints
# named and each finished worker's due call at its current question, the ready rows, the previous dialog, and the registries as counts and
# pointers, the worker additions (config/brief-include.md) among them. The
# read-once contract, backlog and status listings, rule files, full
# supervision protocol and closing reminder are left out, because the session
# already has them or reads them by pointer. A
# compact re-emit takes the same path. The summary aims at 6,000 characters and its test fails above
# 9,000 (bin/fm-startup-memory-budget.sh channels owns the ceilings).
# When any check fails, the RULES line names each gap and the full digest
# follows, rule files and full supervision protocol included. Every other
# harness, and a home without the file, gets the full digest.
#
# Usage: fm-session-start.sh [--reemit] [--source <source>]
#   Prints the ordered digest, or the summary above, to stdout and always exits 0: this is a
#   reporting command, not a gate. A lock refusal is reported as a loud
#   banner inline, never a silent failure or a non-zero exit that would make
#   an agent skip the rest of the digest.
#   Every start but a --reemit also writes that whole output, truncation
#   banner included, under a one-line time-and-source header, to
#   state/.session-start-last.txt, replaced at each start, so a later check
#   can read what a session was told.
#
#   --reemit  This process ALREADY took the helm at its own startup and has
#             only compacted its context. Skip the
#             mutating sweeps that startup already reconciled - the stale Herdr
#             projection cleanup and bootstrap's six mutating sweeps (fleet
#             sync, same-home backlog reconciliation, secondmate convergence and
#             liveness, pending remote handoff retry, X-mode
#             artifact writes) - and
#             re-emit the rest. The wake-queue stage is NOT skipped: queued
#             records arrived after startup, and a session that owns the lock
#             is exactly the session that must drain, handle, and acknowledge
#             them. Lock acquisition still runs, because
#             ownership must be re-verified rather than assumed: fm-lock.sh
#             already treats a lock owned through shared ancestry or a trusted
#             same-session Claude id as its own, so the re-emit proceeds, while
#             a lock another live session took meanwhile still produces the
#             ordinary read-only path. A re-emit keeps the lock, wake queue
#             (its preview up to a byte budget), away posture, and network
#             checks inline, and prints each bulky
#             section - the supervision block, backlog, task meta, status tails,
#             and CONTEXT files - as a one-line pointer to its file or command,
#             so it fits under a harness's hook output cap (Claude: 10,000
#             characters) instead of spilling to a saved file whose whole read
#             would spend the room the compaction just freed. A short RE-EMIT
#             CUE prints first and says to read pointed files only as needed.
#
#   --source  The native session-open source, supplied only by
#             fm-sessionstart-run.sh. A genuine `startup` that owns the active
#             session lock records AGENTS.md's SHA-256 baseline only after the
#             digest completion record is published, keyed to that lock's
#             harness pid. No resume, clear, reset, compact, or other rebuild
#             creates or replaces it. Pi and pi-signed compaction are the only
#             supported stale-cache rebuild pair: a missing baseline, a baseline
#             for another harness pid, or a changed hash causes the complete
#             current AGENTS.md to print before the bulky digest. The baseline
#             remains immutable so every later drifted compaction refreshes
#             again, while an equal baseline emits no instruction refresh.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
COMPLETION_FILE="$STATE/.session-start-complete"
AGENTS_BASELINE_FILE="$STATE/.session-start-agents-baseline"

REEMIT=0
SESSION_SOURCE=
while [ "$#" -gt 0 ]; do
  case "$1" in
    --reemit)
      REEMIT=1
      shift
      ;;
    --source)
      SESSION_SOURCE=${2:-}
      if [ "$#" -ge 2 ]; then shift 2; else shift; fi
      ;;
    --source=*)
      SESSION_SOURCE=${1#--source=}
      shift
      ;;
    -h|--help)
      sed -n '2,/^set -u$/p' "$SCRIPT_DIR/fm-session-start.sh" | sed 's/^# \{0,1\}//; $d'
      exit 0
      ;;
    *)
      printf 'fm-session-start: unknown argument: %s\n' "$1" >&2
      printf 'usage: fm-session-start.sh [--reemit] [--source <source>]\n' >&2
      exit 2
      ;;
  esac
done

# --- 0. runtime bound ---------------------------------------------------------
# The ordered stage list is the contract behind the truncation banner: the child
# names the stage it is entering, and the parent reports every stage at or after
# that one as never emitted. Keep it in the exact order the digest prints.
# The summary (see the SUMMARY note in this file's header) prints its own order,
# and records that list beside the breadcrumb once it is chosen.
SESSION_START_STAGES='lock role bootstrap wake-queue supervision-instructions read-once fleet-state network-checks previous-dialog context next-step'
SESSION_START_SUMMARY_STAGES='lock role rules bootstrap wake-queue supervision-instructions state network-checks waiting fleet-state previous-dialog context'

stage() {  # <stage-name>: breadcrumb for the parent's truncation banner
  [ -n "${FM_SESSION_START_STAGE_FILE:-}" ] || return 0
  printf '%s\n' "$1" > "$FM_SESSION_START_STAGE_FILE" 2>/dev/null || true
}

stage_list() {  # <stage-list>: the order this digest prints, for that banner
  [ -n "${FM_SESSION_START_STAGE_FILE:-}" ] && [ "$FM_SESSION_START_STAGE_FILE" != /dev/null ] || return 0
  printf '%s\n' "$1" > "$FM_SESSION_START_STAGE_FILE.list" 2>/dev/null || true
}

# shellcheck source=bin/fm-timeout-lib.sh
. "$SCRIPT_DIR/fm-timeout-lib.sh"
# shellcheck source=bin/fm-session-lock-lib.sh
. "$SCRIPT_DIR/fm-session-lock-lib.sh"

# The bounded parent: runs the digest as a child under the runtime bound and
# banners any truncation. Its whole output, banner included, is what the
# session was told at start.
session_start_bounded() {
  SESSION_START_BUDGET=${FM_SESSION_START_TIMEOUT:-120}
  # A non-positive or non-numeric budget is not a budget (`timeout 0` disables
  # the deadline outright), so an unusable value falls back to the default
  # rather than silently removing the bound.
  case "$SESSION_START_BUDGET" in ''|*[!0-9]*) SESSION_START_BUDGET=120 ;; esac
  [ "$SESSION_START_BUDGET" -gt 0 ] 2>/dev/null || SESSION_START_BUDGET=120
  SESSION_START_STAGE_FILE=$(mktemp "${TMPDIR:-/tmp}/fm-session-start-stage.XXXXXX" 2>/dev/null) || SESSION_START_STAGE_FILE=
  if [ -z "$SESSION_START_STAGE_FILE" ]; then
    # Without a breadcrumb the bound still holds; only the banner's precision
    # is lost, so the child still runs bounded.
    SESSION_START_STAGE_FILE=/dev/null
  fi
  if [ "$REEMIT" -eq 1 ]; then
    if [ -n "$SESSION_SOURCE" ]; then
      fm_run_timed "$SESSION_START_BUDGET" \
        env FM_SESSION_START_STAGE_FILE="$SESSION_START_STAGE_FILE" \
        "$SCRIPT_DIR/fm-session-start.sh" --reemit --source "$SESSION_SOURCE"
    else
      fm_run_timed "$SESSION_START_BUDGET" \
        env FM_SESSION_START_STAGE_FILE="$SESSION_START_STAGE_FILE" \
        "$SCRIPT_DIR/fm-session-start.sh" --reemit
    fi
  elif [ -n "$SESSION_SOURCE" ]; then
    fm_run_timed "$SESSION_START_BUDGET" \
      env FM_SESSION_START_STAGE_FILE="$SESSION_START_STAGE_FILE" \
      "$SCRIPT_DIR/fm-session-start.sh" --source "$SESSION_SOURCE"
  else
    fm_run_timed "$SESSION_START_BUDGET" \
      env FM_SESSION_START_STAGE_FILE="$SESSION_START_STAGE_FILE" \
      "$SCRIPT_DIR/fm-session-start.sh"
  fi
  SESSION_START_RC=$?
  # ANY nonzero child exit is a truncation: the banner contract promises that
  # a stage that cannot print is named. Exit 124 is the bound firing; any
  # other status means the child died or was killed mid-stage, which truncates
  # silently when unbanned - the parent must banner it, never exit 0 around it.
  if [ "$SESSION_START_RC" -ne 0 ]; then
    SESSION_START_LAST_STAGE=$(cat "$SESSION_START_STAGE_FILE" 2>/dev/null) || SESSION_START_LAST_STAGE=
    [ -n "$SESSION_START_LAST_STAGE" ] || SESSION_START_LAST_STAGE=unknown
    SESSION_START_ORDER=$(cat "$SESSION_START_STAGE_FILE.list" 2>/dev/null) || SESSION_START_ORDER=
    [ -n "$SESSION_START_ORDER" ] || SESSION_START_ORDER=$SESSION_START_STAGES
    SESSION_START_PENDING=$(
      printf '%s\n' "$SESSION_START_ORDER" | tr ' ' '\n' |
        awk -v from="$SESSION_START_LAST_STAGE" '$0 == from {seen = 1} seen' | tr '\n' ' '
    )
    [ -n "${SESSION_START_PENDING# }" ] || SESSION_START_PENDING='(unknown - the digest may be incomplete anywhere)'
    BAR='●━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━'
    printf '\n%s\n' "$BAR"
    if [ "$SESSION_START_RC" -eq 124 ]; then
      printf '●  STARTUP TRUNCATED - SESSION START HIT ITS %ss RUNTIME BOUND\n' "$SESSION_START_BUDGET"
    else
      printf '●  STARTUP TRUNCATED - SESSION START DIED UNEXPECTEDLY (exit %s, not its runtime bound)\n' "$SESSION_START_RC"
    fi
    printf '●  It stopped during the "%s" stage, so everything above is COMPLETE\n' "$SESSION_START_LAST_STAGE"
    printf '●  only up to that point.\n'
    printf '●  RECONCILE these stages before acting on anything they would have shown:\n'
    printf '●    %s\n' "${SESSION_START_PENDING% }"
    printf '●  Rerun bin/fm-session-start.sh now to finish taking the helm. If it truncates\n'
    if [ "$SESSION_START_RC" -eq 124 ]; then
      printf '●  again, raise FM_SESSION_START_TIMEOUT and report the slow stage - a stage that\n'
      printf '●  cannot finish inside the bound is a fleet problem, not a reporting detail.\n'
    else
      printf '●  again, report the exit status and the stage - raising the runtime bound\n'
      printf '●  cannot help a digest that died, and a stage that dies is a fleet problem.\n'
    fi
    printf '%s\n' "$BAR"
  fi
  [ "$SESSION_START_STAGE_FILE" = /dev/null ] || rm -f "$SESSION_START_STAGE_FILE" "$SESSION_START_STAGE_FILE.list" 2>/dev/null || true
}

# A session start (not a compaction's re-emit) also keeps its output in
# SESSION_START_SAVED, replaced at each start, so a later check of what a
# session said can read what it was told. The output still streams to the
# harness as it prints; saving is best effort and never changes this
# reporting command's output or exit status.
SESSION_START_SAVED="$STATE/.session-start-last.txt"
if [ -z "${FM_SESSION_START_STAGE_FILE:-}" ]; then
  SESSION_START_SAVE_TMP=
  if [ "$REEMIT" -eq 0 ] && [ -d "$STATE" ] && [ ! -L "$STATE" ] && [ ! -L "$SESSION_START_SAVED" ]; then
    # A start killed before its rename leaves its scratch copy; one an hour
    # old outlived any start's runtime bound, so it is no one's.
    find "$STATE" -maxdepth 1 -type f -name '.session-start-last.??????' -mmin +60 -exec rm -f {} + 2>/dev/null || true
    SESSION_START_SAVE_TMP=$(umask 077 && mktemp "$STATE/.session-start-last.XXXXXX" 2>/dev/null) || SESSION_START_SAVE_TMP=
  fi
  if [ -z "$SESSION_START_SAVE_TMP" ]; then
    session_start_bounded
    exit 0
  fi
  printf 'session start at %s UTC (%s local), source %s\n\n' \
    "$(date -u '+%Y-%m-%d %H:%M:%S')" "$(date '+%Y-%m-%d %H:%M:%S %Z')" "${SESSION_SOURCE:-none}" \
    > "$SESSION_START_SAVE_TMP" 2>/dev/null || true
  session_start_bounded | tee -a "$SESSION_START_SAVE_TMP"
  mv -f "$SESSION_START_SAVE_TMP" "$SESSION_START_SAVED" 2>/dev/null || rm -f "$SESSION_START_SAVE_TMP" 2>/dev/null || true
  exit 0
fi

PRIMARY_HARNESS=$("$SCRIPT_DIR/fm-harness.sh" 2>/dev/null || printf unknown)

# shellcheck source=bin/fm-backend.sh
. "$SCRIPT_DIR/fm-backend.sh"
# shellcheck source=bin/fm-tasks-axi-lib.sh
. "$SCRIPT_DIR/fm-tasks-axi-lib.sh"
# shellcheck source=bin/fm-public-followup-lib.sh
. "$SCRIPT_DIR/fm-public-followup-lib.sh"
# shellcheck source=bin/fm-trace-context-lib.sh
. "$SCRIPT_DIR/fm-trace-context-lib.sh"
# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"
# shellcheck source=bin/fm-line-cap-lib.sh
. "$SCRIPT_DIR/fm-line-cap-lib.sh"
# shellcheck source=bin/fm-hold-reason-lib.sh
. "$SCRIPT_DIR/fm-hold-reason-lib.sh"
# shellcheck source=bin/fm-classify-lib.sh
. "$SCRIPT_DIR/fm-classify-lib.sh"
# shellcheck source=bin/fm-dod-lib.sh
. "$SCRIPT_DIR/fm-dod-lib.sh"
# shellcheck source=bin/fm-claude-local-lib.sh
. "$SCRIPT_DIR/fm-claude-local-lib.sh"
# shellcheck source=bin/fm-startup-memory-budget-lib.sh
. "$SCRIPT_DIR/fm-startup-memory-budget-lib.sh"

# One tasks-axi compatibility verdict per session start. The probe costs three
# tasks-axi subprocesses and this digest needs the same answer twice - here for
# the backlog listing and again inside the fm-bootstrap.sh child, which reports
# an incompatible build as OUTDATED. Computing it once and handing it, with the
# reason behind it, to that child collapses six subprocesses to three; the reason
# travels too so the child's OUTDATED requirement text names a missing capability
# without running the child's own `--help` probes over again. fm-tasks-axi-lib.sh
# owns both reuse layers and the one-hop consumption rule that keeps them out of
# any agent's environment.
if fm_tasks_axi_compatible; then TASKS_AXI_COMPATIBLE=1; else TASKS_AXI_COMPATIBLE=0; fi
TASKS_AXI_CHECK_REASON=$(fm_tasks_axi_check_reason)

STATUS_TAIL=${FM_SESSION_START_STATUS_TAIL:-5}
case "$STATUS_TAIL" in ''|*[!0-9]*) STATUS_TAIL=5 ;; esac
QUEUED_LIMIT=${FM_SESSION_START_QUEUED_LIMIT:-20}
case "$QUEUED_LIMIT" in ''|*[!0-9]*|0) QUEUED_LIMIT=20 ;; esac
# One per-task endpoint read may never outlive this bound: a hung backend CLI
# becomes that task's endpoint: error line instead of the digest's whole
# runtime budget.
ENDPOINT_TIMEOUT=${FM_SESSION_START_ENDPOINT_TIMEOUT:-10}
case "$ENDPOINT_TIMEOUT" in ''|*[!0-9]*) ENDPOINT_TIMEOUT=10 ;; esac
[ "$ENDPOINT_TIMEOUT" -gt 0 ] 2>/dev/null || ENDPOINT_TIMEOUT=10
# The T3 restart recovery rings each affected worker once; this bounds the
# whole recovery, not one ring.
T3_RESTART_TIMEOUT=${FM_SESSION_START_T3_RESTART_TIMEOUT:-60}
case "$T3_RESTART_TIMEOUT" in ''|*[!0-9]*|0) T3_RESTART_TIMEOUT=60 ;; esac
BACKLOG_FIELDS=blocked_by,hold_kind,hold_reason

RULE='================================================================================'
SUBRULE='--------------------------------------------------------------------------------'

section() { printf '\n%s\n%s\n%s\n' "$RULE" "$1" "$RULE"; }
subsection() { printf '\n%s\n%s\n' "$1" "$SUBRULE"; }

# A context re-emit prints this one line in place of a bulky section, so the
# whole re-emit stays under a harness's hook output cap (see the RE-EMIT note
# in this file's header).
print_reemit_pointer() {  # <path> <what to read it for>
  printf 'not reprinted in a context re-emit; read %s %s\n' "$1" "$2"
}

# The wake queue preview is the one section a re-emit keeps inline, and its
# sections are capped one by one but not together, so a re-emit prints only
# its first REEMIT_PREVIEW_BYTES bytes, whole lines only, and names how many
# lines the turn's own drain presents beyond them. A session start prints it
# whole.
REEMIT_PREVIEW_BYTES=2500
print_wake_preview() {  # <preview>
  [ -n "$1" ] || return 0
  if [ "$REEMIT" -eq 0 ]; then
    printf '%s\n' "$1"
    return 0
  fi
  printf '%s\n' "$1" | LC_ALL=C awk -v budget="$REEMIT_PREVIEW_BYTES" '
    !cut && used + length($0) + 1 <= budget { print; used += length($0) + 1; next }
    { cut++ }
    END { if (cut) printf "WAKE QUEUE: %d more preview lines not reprinted in a context re-emit (byte cap); bin/fm-wake-drain.sh presents them all.\n", cut }'
}

# print_file_or_absent <path> <label>: full contents under a labeled
# subsection, or an explicit ABSENT marker. Absence is semantically
# meaningful for every one of these files (captain.md absent = firstmate
# repo built-in defaults, projects.md absent = rebuild from clones, etc. -
# the session-start-recovery skill) and must never be confused with an empty-but-present
# file, so the two cases print differently.
print_file_or_absent() {
  local path=$1 label=$2
  subsection "$label"
  if [ -f "$path" ]; then
    if [ -s "$path" ] && [ "$REEMIT" -eq 1 ]; then
      print_reemit_pointer "$path" "before work it governs"
    elif [ -s "$path" ]; then
      cat "$path"
    else
      printf '(present, empty)\n'
    fi
  else
    printf 'ABSENT\n'
  fi
}

print_backlog_pointer() {
  printf 'Full task bodies remain available on demand: bin/fm-tasks-axi.sh show <id> --full when compatible tasks-axi is available, or data/backlog.md.\n'
}

# A queued title line whose own text already marks it held or blocked. The
# manual renderer has no task model, so this is the only signal it gets, and it
# is the one tasks-axi's markdown backend writes: "(hold: ...)", "(hold-kind:
# ...)", and "blocked-by: ...". Bracket expressions rather than backslashes,
# because awk's -v applies escape processing before the regex is ever compiled.
MANUAL_KEEP_RE='[(]hold|blocked-by:'

print_backlog_manual_compact() {
  local path=$1 reason=$2
  printf 'compact backlog listing (%s; done rows omitted; every in-flight, held, and blocked title line kept; other queued bounded to %s; indented task bodies omitted)\n' \
    "$reason" "$QUEUED_LIMIT"
  awk -v max="$QUEUED_LIMIT" -v keep_re="$MANUAL_KEEP_RE" '
    function state_for_heading(line, heading) {
      heading = line
      sub(/^##[[:space:]]+/, "", heading)
      sub(/[[:space:]]+$/, "", heading)
      if (heading == "In flight") return "in_flight"
      if (heading == "Queued") return "queued"
      if (heading == "Done") return "done"
      return ""
    }
    /^##[[:space:]]+/ {
      state = state_for_heading($0)
      # The Done heading is recognized so its items are skipped, never printed.
      if (state != "" && state != "done") print $0
      next
    }
    state != "done" && /^[-*][[:space:]]+/ && /[(]hold-kind: parked[)]/ { parked++; next }
    state == "in_flight" && /^[-*][[:space:]]+/ { in_flight++; print $0; next }
    state == "done" && /^[-*][[:space:]]+/ { done_total++; next }
    state == "queued" && /^[-*][[:space:]]+/ && /[(]kind: idea[)]/ { ideas++; next }
    state == "queued" && /^[-*][[:space:]]+/ {
      queued_total++
      if ($0 ~ keep_re) { gated++; print $0; next }
      if (plain_shown < max) { plain_shown++; print $0 }
      next
    }
    END {
      plain_total = queued_total - gated
      if (in_flight + queued_total + done_total + ideas + parked == 0) {
        print "(no backlog item title lines found)"
      } else {
        printf "(shown %d in-flight, %d held or blocked queued, %d of %d other queued title line(s); %d done row(s) omitted)\n", \
          in_flight, gated, plain_shown, plain_total, done_total
        if (plain_total > plain_shown) {
          printf "(%d more queued - raise FM_SESSION_START_QUEUED_LIMIT or read data/backlog.md for the rest)\n", plain_total - plain_shown
        }
        if (ideas > 0) printf "(%d idea(s) left out, never dispatchable)\n", ideas
        if (parked > 0) printf "(%d parked item(s) left out, not named until the captain asks for the pile)\n", parked
      }
    }
  ' "$path" | fm_hold_reason_decode_stream markdown
}

# tasks-axi closes every listing with its own help block. This section composes
# four listings, so keeping them would repeat the same pointers four times, once
# per group, each carrying this home's full backlog path. The section prints one
# equivalent pointer of its own (print_backlog_pointer), so the per-group help
# blocks stop at their `help[` header instead.
strip_axi_help() {
  awk '/^help\[/ { exit } { print }'
}

# Bound the dispatchable-now listing without rewriting the tool's own rendering:
# `tasks-axi ready` rows are the indented lines under its ready[N]{...} header,
# and every other line it prints (its count, its public-followup line) passes
# through untouched. Whatever is cut is disclosed exactly.
print_ready_queued_bounded() {
  local ready=$1
  printf '%s\n' "$ready" | awk -v max="$QUEUED_LIMIT" '
    /^help\[/ { exit }
    /^ready\[/ { rows = 1; print; next }
    rows && /^[[:space:]]/ {
      total++
      if (shown < max) { print; shown++ }
      next
    }
    { rows = 0; print }
    END {
      if (total > 0) {
        printf "(shown %d of %d ready queued item(s))\n", shown, total
        if (total > shown) {
          printf "(%d more queued - bin/fm-tasks-axi.sh ready)\n", total - shown
        }
      }
    }
  '
}

print_backlog_tasks_axi_compact() {
  local path=$1 in_flight held blocked ready parked err
  if ! in_flight=$(tasks-axi list --file "$path" --state in_flight --fields "$BACKLOG_FIELDS" 2>&1); then
    err=$in_flight
  elif ! held=$(tasks-axi list --file "$path" --state held --fields "$BACKLOG_FIELDS" 2>&1); then
    err=$held
  elif ! blocked=$(tasks-axi list --file "$path" --state queued --blocked --fields "$BACKLOG_FIELDS" 2>&1); then
    err=$blocked
  elif ! ready=$(tasks-axi ready --file "$path" 2>&1); then
    err=$ready
  elif ! parked=$(tasks-axi list --file "$path" --state queued --fields hold_kind 2>&1); then
    err=$parked
  else
    parked=$( { printf '%s\n' "$in_flight" | fm_tasks_axi_list_without_parked ids
      printf '%s\n' "$parked" | fm_tasks_axi_list_without_parked ids; } | sort -u)
    printf 'compact backlog listing (tasks-axi; done rows omitted; every in-flight, held, and blocked row shown in full except the parked pile, which is only counted; ready queued bounded to %s; task bodies omitted)\n' \
      "$QUEUED_LIMIT"
    printf '\nin flight:\n'
    printf '%s\n' "$in_flight" | fm_tasks_axi_list_without_parked | fm_hold_reason_decode_stream | strip_axi_help
    printf '\nheld (captain- or time-gated; an in-flight item that is also held appears in both groups):\n'
    printf '%s\n' "$held" | fm_tasks_axi_list_without_parked | fm_hold_reason_decode_stream | strip_axi_help
    printf '\nblocked queued:\n'
    printf '%s\n' "$blocked" | fm_tasks_axi_list_without_parked | fm_hold_reason_decode_stream | strip_axi_help
    printf '\nready queued (dispatchable now):\n'
    print_ready_queued_bounded "$(printf '%s\n' "$ready" | fm_tasks_axi_ready_without_ideas "$parked")"
    [ -z "$parked" ] || printf '\nparked: %s left out, not named until the captain asks for the pile (bin/fm-parked-pile.sh list)\n' \
      "$(printf '%s\n' "$parked" | grep -c .)"
    return 0
  fi
  printf 'tasks-axi compact listing failed; falling back to title-line rendering.\n'
  printf '%s\n' "$err"
  print_backlog_manual_compact "$path" "fallback"
}

print_backlog_compact() {
  local path=$1 label=$2
  subsection "$label"
  if [ -f "$path" ]; then
    if [ -s "$path" ] && [ "$REEMIT" -eq 1 ]; then
      print_reemit_pointer "$path" "(or bin/fm-tasks-axi.sh list) when this turn needs the backlog"
    elif [ -s "$path" ]; then
      if fm_tasks_axi_backend_available "$CONFIG"; then
        print_backlog_tasks_axi_compact "$path"
      elif fm_backlog_backend_manual "$CONFIG"; then
        print_backlog_manual_compact "$path" "manual backend"
      else
        print_backlog_manual_compact "$path" "tasks-axi unavailable or incompatible"
      fi
      print_backlog_pointer
    else
      printf '(present, empty)\n'
    fi
  else
    printf 'ABSENT\n'
  fi
}

print_status_tail() {
  local status=$1 line
  [ "$REEMIT" -eq 0 ] || return 0
  printf 'status tail (last %s line(s), each capped at %s characters, wake-EVENT history, not current state; full log: %s):\n' \
    "$STATUS_TAIL" "$FM_LINE_CAP_DEFAULT" "$status"
  # A crewmate writes its own status lines, so their length is unbounded: one
  # observed line ran 865 characters. Cap each one the way the wake digest's
  # OPEN DECISIONS section does; the lede carries the state word and the key,
  # and the full log path above reaches the rest.
  while IFS= read -r line || [ -n "$line" ]; do
    fm_cap_line "$line"
  done < <(tail -n "$STATUS_TAIL" "$status")
}

# fm_session_start_worker_read <meta-file> <id> <busy>: ONE bounded,
# crash-isolated read of a task's recorded endpoint. The read runs in its own
# bash under fm_run_timed's bound instead of in this digest process, because
# a per-task backend liveness read that dies mid-read would otherwise take
# every later stage with it. Isolation turns any death, hang, or nonzero
# surprise in one task's read into that task's own endpoint line - never a
# silently missing rest of digest. The inner bash re-sources its libraries
# per read; that cost is a few milliseconds per task and buys the isolation.
# When <busy> is 1 and the endpoint is alive, the same read also asks whether
# the worker's turn is running right now, by the same busy reading
# bin/fm-crew-state.sh reports as "harness busy": bin/fm-busy-lib.sh's
# fm_busy_classify_captured, the one owner of the semantic busy contract. Only
# an exact busy verdict counts; idle, unknown, a failed busy read, and one cut
# off by the bound answer no, so nothing is promoted to working on a guess.
# Prints "alive", then "busy" on its own line when it is, and exits 0 when the
# endpoint answered alive; otherwise exits with the read's own status: 124 for
# the bound, 128 and above for a signal death, any other nonzero for an
# endpoint that is gone.
fm_session_start_worker_read() {  # <meta-file> <id> <busy>
  local meta=$1 id=$2 backend target harness out rc=0
  backend=$(fm_backend_of_meta "$meta")
  target=$(fm_backend_target_of_meta "$meta")
  [ -n "$target" ] || target=$(fm_meta_get "$meta" window)
  harness=$(fm_meta_get "$meta" harness)
  # shellcheck disable=SC2016  # Positional parameters expand inside the child bash, not here.
  out=$(fm_run_timed "$ENDPOINT_TIMEOUT" bash -c '
    . "$1"; . "$2"; . "$3"
    fm_backend_target_exists "$4" "$5" "fm-$7" >/dev/null || exit $?
    printf "alive\n"
    [ "$9" = 1 ] || exit 0
    verdict=$(fm_busy_classify_captured "$4" "$5" "$6" "$7" "$8" "fm-$7" 2>/dev/null) || exit 0
    [ "${verdict%% *}" != busy ] || printf "busy\n"
  ' _ "$SCRIPT_DIR/fm-tmux-lib.sh" "$SCRIPT_DIR/fm-backend.sh" "$SCRIPT_DIR/fm-busy-lib.sh" \
    "$backend" "$target" "$harness" "$id" "$STATE" "$3") || rc=$?
  case "$out" in
    alive*) printf '%s\n' "$out" ;;
    *) [ "$rc" -ne 0 ] || rc=1; return "$rc" ;;
  esac
}

hash_file_sha256() {
  local file=$1 digest
  [ -f "$file" ] || return 1
  if command -v shasum >/dev/null 2>&1; then
    digest=$(shasum -a 256 "$file" 2>/dev/null | awk '
      length($1) == 64 && $1 !~ /[^[:xdigit:]]/ { print "sha256:" $1; found=1; exit }
      END { if (!found) exit 1 }
    ') && [ -n "$digest" ] && { printf '%s\n' "$digest"; return 0; }
  fi
  if command -v sha256sum >/dev/null 2>&1; then
    digest=$(sha256sum "$file" 2>/dev/null | awk '
      length($1) == 64 && $1 !~ /[^[:xdigit:]]/ { print "sha256:" $1; found=1; exit }
      END { if (!found) exit 1 }
    ') && [ -n "$digest" ] && { printf '%s\n' "$digest"; return 0; }
  fi
  return 1
}

# The baseline describes instructions this true session started with, not the
# most recently emitted instructions. It is intentionally immutable for this
# lock owner: every later stale-context rebuild needs the current file again.
write_agents_baseline() {  # <lock-pid> <agents-hash>
  local lock_pid=$1 agents_hash=$2 tmp
  [ -n "$lock_pid" ] && [ -n "$agents_hash" ] || return 1
  tmp=$(mktemp "$STATE/.session-start-agents-baseline.XXXXXX" 2>/dev/null) || return 1
  if printf '%s\n%s\n' "$lock_pid" "$agents_hash" > "$tmp" 2>/dev/null \
    && mv -f "$tmp" "$AGENTS_BASELINE_FILE" 2>/dev/null; then
    return 0
  fi
  rm -f "$tmp" 2>/dev/null || true
  return 1
}

agents_baseline_drifted() {  # <rebuilding-session-pid>
  local lock_pid=$1 baseline_pid baseline_hash current_hash
  [ -f "$AGENTS_BASELINE_FILE" ] && [ ! -L "$AGENTS_BASELINE_FILE" ] || return 0
  baseline_pid=$(sed -n '1p' "$AGENTS_BASELINE_FILE" 2>/dev/null || true)
  baseline_hash=$(sed -n '2p' "$AGENTS_BASELINE_FILE" 2>/dev/null || true)
  current_hash=$(hash_file_sha256 "$FM_ROOT/AGENTS.md" 2>/dev/null || true)
  [ -n "$current_hash" ] || return 0
  [ "$baseline_pid" = "$lock_pid" ] && [ "$baseline_hash" = "$current_hash" ] && return 1
  return 0
}

# Only run-tier source pairs with both a stale native instruction cache and a
# working Firstmate delivery path arrive here. Claude fresh-reads on reset, and
# Codex has no tracked interactive reset delivery path.
agents_refresh_required() {  # <rebuilding-session-pid>
  local lock_pid=$1
  case "$PRIMARY_HARNESS:$SESSION_SOURCE" in
    pi:compact|pi-signed:compact) ;;
    *) return 1 ;;
  esac
  agents_baseline_drifted "$lock_pid"
}

print_agents_refresh_if_required() {  # <rebuilding-session-pid>
  local lock_pid=$1
  agents_refresh_required "$lock_pid" || return 0
  section "CURRENT AGENTS.md - INSTRUCTION REFRESH"
  if [ -f "$FM_ROOT/AGENTS.md" ]; then
    cat <<'EOF'
The complete on-disk AGENTS.md below supersedes the instruction copy this session
started with. Apply it as the current Firstmate instruction contract.

EOF
    cat "$FM_ROOT/AGENTS.md"
  else
    printf 'The original AGENTS.md baseline no longer matches, but the current file is absent.\n'
  fi
}

# state/t3-main-thread answers "which T3 thread is FirstMate" for anything that
# must reach it (an incident listener, a notifier), and lets bin/fm-lock.sh tell
# a refused session that the holder runs on its own thread. The session lock already
# decides which session is the live FirstMate, so only a session that holds the
# lock may touch the record: a locked T3 session publishes its thread id by
# atomic rename, a locked non-T3 session removes a stale record, and a refused
# session never reaches this function. An id with characters outside the plain
# id alphabet is treated as no usable id rather than written.
record_t3_main_thread() {
  local record="$STATE/t3-main-thread" id=${T3CODE_THREAD_ID:-} tmp
  case "$id" in
    ''|*[!A-Za-z0-9._-]*) rm -f "$record" 2>/dev/null || true; return 0 ;;
  esac
  tmp=$(mktemp "$STATE/.t3-main-thread.XXXXXX" 2>/dev/null) || return 0
  if printf '%s\n' "$id" > "$tmp" 2>/dev/null && mv -f "$tmp" "$record" 2>/dev/null; then
    return 0
  fi
  rm -f "$tmp" 2>/dev/null || true
}

# --- the summary (Claude with CLAUDE.local.md) ----------------------------------
# The SUMMARY note in this file's header owns what this path prints and why.
SUMMARY=0
SUMMARY_CANDIDATE=0
if [ "$PRIMARY_HARNESS" = claude ] && [ -f "$FM_ROOT/CLAUDE.local.md" ]; then
  SUMMARY_CANDIDATE=1
fi

# <path> with its folder resolved physically, so two spellings of one file match.
summary_physical_path() {  # <path>
  local dir
  dir=$(CDPATH='' cd -P -- "$(dirname -- "$1")" 2>/dev/null && pwd -P) || { printf '%s' "$1"; return 0; }
  printf '%s/%s' "$dir" "$(basename -- "$1")"
}

# Check this home's always-loaded rules: CLAUDE.local.md's every import exists,
# it imports every rule file the full digest would print, and it imports the
# supervision core files this session needs (bin/fm-supervision-instructions.sh
# --core-files owns which), and Claude may load every import it reaches outside
# the code root. Sets SUMMARY=1 and RULES_LINE to the confirming RULES line
# when all of that holds; otherwise sets RULES_LINE to one loud RULES line
# naming each gap and leaves SUMMARY=0, so the full digest follows.
check_always_loaded_rules() {
  local file="$FM_ROOT/CLAUDE.local.md" target path imported='' rule_names='' cores='' found=0
  local problems='' notes='' want core needed core_name targets external='' root
  root=$(CDPATH='' cd -P -- "$FM_ROOT" 2>/dev/null && pwd -P) || root=$FM_ROOT
  targets=$(fm_claude_local_imports "$file")
  while IFS= read -r target; do
    [ -n "$target" ] || continue
    path=$(fm_claude_local_import_path "$target" "$FM_ROOT")
    if [ ! -f "$path" ]; then
      problems="$problems; it imports $target, which does not exist"
      continue
    fi
    found=$((found + 1))
    path=$(summary_physical_path "$path")
    imported="$imported$path
"
    case "$path" in "$root"/*) ;; *) external="$external${external:+, }$target" ;; esac
    case "$target" in
      docs/supervision-protocols/core/*.md)
        core_name=${target#docs/supervision-protocols/core/}
        cores="$cores${cores:+, }${core_name%.md}"
        ;;
      *) rule_names="$rule_names${rule_names:+, }$target" ;;
    esac
  done <<EOF
$targets
EOF
  for want in "$DATA/captain.md" "$DATA/captain-shared.md" "$FM_ROOT/preferences/firstmate.md" \
    "$FM_ROOT/preferences/crew.md" "$DATA/learnings.md"; do
    [ -f "$want" ] || continue
    case $'\n'"$imported" in
      *$'\n'"$(summary_physical_path "$want")"$'\n'*) ;;
      *) problems="$problems; it does not import ${want#"$FM_HOME"/}" ;;
    esac
  done
  needed=$("$SCRIPT_DIR/fm-supervision-instructions.sh" --harness "$PRIMARY_HARNESS" --read-only "$READ_ONLY" --core-files 2>/dev/null) \
    || problems="$problems; the supervision core files this session needs could not be listed"
  while IFS= read -r core; do
    [ -n "$core" ] || continue
    case $'\n'"$imported" in
      *$'\n'"$(summary_physical_path "$FM_ROOT/$core")"$'\n'*) ;;
      *) problems="$problems; it does not import $core, which this session needs" ;;
    esac
  done <<EOF
$needed
EOF
  for core in claude supervision-host t3-thread; do
    case ",${cores// /}," in *",$core,"*) ;; *) continue ;; esac
    case "$needed" in
      *"core/$core.md"*) ;;
      *) notes="$notes Its $core core does not apply to this session, so set it aside." ;;
    esac
  done
  if [ -n "$external" ] && ! fm_claude_external_imports_approved "$FM_ROOT"; then
    problems="$problems; it imports $external from outside $FM_ROOT, and Claude's config records no approval to load imports from outside this project"
  fi
  if [ -n "$problems" ]; then
    RULES_LINE=$(printf 'RULES: CLAUDE.local.md is not complete for this session (%s), so its rules may be missing here: the rule files and the full supervision protocol are printed below in full instead. Fix CLAUDE.local.md before relying on it.' \
      "${problems#; }")
    return 0
  fi
  SUMMARY=1
  RULES_LINE=$(printf 'RULES: loaded with every request from CLAUDE.local.md: %s%s. All %s files found.%s' \
    "${rule_names:-no rule files}" "${cores:+, supervision core ($cores)}" "$found" "$notes")
}

# One "<label> (<n>): a, b, and N more" line, its names cut to a budget.
summary_group() {  # <label> <names, one per line>
  local label=$1 group_names=$2 kept='' name n=0 shown=0 budget=600
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    n=$((n + 1))
    if [ $(( ${#kept} + ${#name} + 2 )) -le "$budget" ]; then
      kept="$kept${kept:+, }$name"
      shown=$((shown + 1))
    fi
  done <<EOF
$group_names
EOF
  [ "$n" -gt 0 ] || return 0
  if [ "$shown" -lt "$n" ]; then
    printf '  %s (%s): %s, and %s more\n' "$label" "$n" "$kept" $((n - shown))
  else
    printf '  %s (%s): %s\n' "$label" "$n" "$kept"
  fi
}

# A finished worker's held captain call at its current question: one line per
# finished worker with a due call raised for it (the hold's origin), naming
# the call and its hold reason, cut to one short line that keeps the call's
# options (fm_cap_decision_var). A done line is written
# once and goes stale as the work moves on, while the hold reason is revised
# with it, so a reply about the call cites the question now asked. Reads the
# backlog through bin/fm-fleet-snapshot.sh under the endpoint bound, at most
# four lines of 360 characters, or up to twice that for options; prints nothing
# when the read fails or no finished worker holds a due call.
print_finished_calls() {  # <finished-ids, one per line>
  local ids snapshot lines line n
  ids=$(printf '%s' "$1" | awk 'NF' | jq -Rsc 'split("\n") | map(select(length > 0))' 2>/dev/null) || return 0
  [ "$ids" != '[]' ] || return 0
  snapshot=$(fm_run_timed "$ENDPOINT_TIMEOUT" env FM_HOME="$FM_HOME" \
    "$SCRIPT_DIR/fm-fleet-snapshot.sh" --contribution-input 2>/dev/null) || return 0
  lines=$(printf '%s' "$snapshot" | jq -r --argjson ids "$ids" '
    .backlog.records[]
    | select(.structured and .state != "done" and .hold_kind == "captain"
        and (.hold_bucket == "live" or .hold_bucket == "aged")
        and .hold_origin != null and (.hold_origin as $o | $ids | index($o)))
    | "\(.hold_origin): its call \(.id) now asks: \((.hold_reason // "") | gsub("[[:cntrl:]]+"; " "))"' 2>/dev/null) || return 0
  [ -n "$lines" ] || return 0
  n=0
  while IFS= read -r line; do
    n=$((n + 1))
    [ "$n" -le 4 ] || continue
    fm_cap_decision_var "    $line" 360
    printf '%s\n' "$FM_LINE_CAP_LINE"
  done <<EOF
$lines
EOF
  [ "$n" -le 4 ] || printf '    and %s more finished workers'"'"' calls (bin/fm-tasks-axi.sh show <call> --full)\n' $((n - 4))
}

# WORK UNDER WAY: every task record, with each recorded endpoint read once,
# bounded, exactly as the full digest reads it. A dead or unreadable endpoint,
# or none recorded, is named on its own line only, since stuck-crewmate-recovery
# starts from it. Every live worker (second mates aside) is grouped by its
# newest status declaration (fm-classify-lib.sh's status_current_line, which
# keeps an open decision ahead of later events), so the groups add up to one
# count of the workers running: every one whose endpoint answered alive,
# whatever its newest line, since a worker paused on a job, a lock, or a
# resolved line is still running; the finished ones among them are named in
# that count, because they only wait for cleanup. A local-only task whose
# newest ready report is already landed (fm_dod_local_ready_landed) waits for no
# landing: it is working while its endpoint is busy, since a worker carries on
# after a ready report, and otherwise landed and waiting for cleanup.
print_work_under_way() {
  local meta id kind window endpoint_rc status line verb total=0 orphans='' read_out want_busy landed
  local live=0 live_finished=0
  local working='' finished='' landed_ids='' deciding='' blocked='' paused='' failed='' fresh='' other='' mates='' dead='' unreadable='' unknown=''
  local paused_verb=${FM_CLASSIFY_PAUSED_VERB:-$FM_CLASSIFY_PAUSED_VERB_DEFAULT}
  local captain_held_verb=${FM_CLASSIFY_CAPTAIN_HELD_VERB:-$FM_CLASSIFY_CAPTAIN_HELD_VERB_DEFAULT}
  for meta in "$STATE"/*.meta; do
    [ -f "$meta" ] || continue
    total=$((total + 1))
    id=$(basename "$meta" .meta)
    kind=$(fm_meta_get "$meta" kind)
    window=$(fm_meta_get "$meta" window)
    verb=
    want_busy=0
    landed=0
    if [ "$kind" != secondmate ]; then
      status="$STATE/$id.status"
      line=''
      [ ! -f "$status" ] || line=$(status_current_line "$status" "$kind")
      verb=$(status_line_verb "$line")
      case "$verb" in
        ''|working|done|needs-decision|blocked|failed|"$paused_verb"|"$captain_held_verb") ;;
        *) verb=other ;;
      esac
      # A live worker whose newest line says nothing about what it is doing is
      # running when its endpoint is busy: a freshly spawned worker has not
      # written its first line yet, and a note or a closed decision is no stop.
      # An idle worker keeps the group its line names.
      case "$verb" in ''|other) want_busy=1 ;; esac
      if [ "$verb" = "done" ] && fm_dod_local_ready_landed "$STATE" "$id" "$line"; then
        landed=1
        want_busy=1
      fi
    fi
    read_out=
    endpoint_rc=0
    if [ -n "$window" ]; then
      read_out=$(fm_session_start_worker_read "$meta" "$id" "$want_busy") || endpoint_rc=$?
      if [ "$endpoint_rc" -eq 124 ] || [ "$endpoint_rc" -ge 128 ]; then
        unreadable="$unreadable$id
"
      elif [ "$endpoint_rc" -ne 0 ]; then
        dead="$dead$id
"
      fi
    fi
    if [ "$kind" = secondmate ]; then
      mates="$mates$id
"
      continue
    fi
    if [ -z "$window" ]; then
      unknown="$unknown$id
"
      continue
    fi
    [ "$endpoint_rc" -eq 0 ] || continue
    live=$((live + 1))
    case "$read_out" in *busy*) verb=working ;; esac
    [ "$verb" != "done" ] || [ "$landed" -eq 0 ] || verb=landed
    case "$verb" in
      working) working="$working$id
" ;;
      landed)
        live_finished=$((live_finished + 1))
        landed_ids="$landed_ids$id
" ;;
      done|"$captain_held_verb")
        # A captain-held line hands the call to another record and the worker
        # stops there: it waits for cleanup like finished work.
        live_finished=$((live_finished + 1))
        finished="$finished$id
" ;;
      needs-decision) deciding="$deciding$id
" ;;
      blocked) blocked="$blocked$id
" ;;
      failed) failed="$failed$id
" ;;
      "$paused_verb") paused="$paused$id
" ;;
      '') fresh="$fresh$id
" ;;
      *) other="$other$id
" ;;
    esac
  done
  for status in "$STATE"/*.status; do
    [ -f "$status" ] || continue
    id=$(basename "$status" .status)
    [ -f "$STATE/$id.meta" ] || orphans="$orphans$id
"
  done
  if [ "$total" -eq 0 ]; then
    printf 'WORK UNDER WAY: none recorded.\n'
  else
    printf 'WORK UNDER WAY: %s task records (not %s in progress), grouped by each one'"'"'s newest status line; bin/fm-crew-state.sh <id> owns its current state\n' "$total" "$total"
    printf '  live workers (endpoint alive, whatever the newest line; the number running): %s, of which %s finished and wait for cleanup or landing\n' \
      "$live" "$live_finished"
  fi
  summary_group working "$working"
  summary_group 'finished, waiting for cleanup or landing' "$finished"
  summary_group 'landed, waiting for cleanup' "$landed_ids"
  print_finished_calls "$finished"
  summary_group 'open decision' "$deciding"
  summary_group blocked "$blocked"
  summary_group paused "$paused"
  summary_group failed "$failed"
  summary_group 'no status yet' "$fresh"
  summary_group 'other status' "$other"
  summary_group 'second mates' "$mates"
  summary_group 'endpoint dead (stuck-crewmate-recovery)' "$dead"
  summary_group "endpoint unreadable within ${ENDPOINT_TIMEOUT}s" "$unreadable"
  summary_group 'endpoint unknown (no window recorded)' "$unknown"
  summary_group 'status logs with no task record' "$orphans"
}

# FIRSTMATE'S OWN JOBS: each build, release, or install firstmate started for
# itself with bin/fm-job.sh start --firstmate and still running. It belongs to
# no task, so the work list above cannot show it; its end, a lost one included,
# arrives as a wake. Silent when none runs.
print_own_jobs() {
  local n outcome started log command at lines=''
  [ -d "$STATE/firstmate-jobs" ] || return 0
  while IFS=$'\t' read -r n outcome _ started log command; do
    [ "$outcome" = running ] || continue
    started=${started#started=}
    at=$(date -u -r "$started" '+%Y-%m-%d %H:%MZ' 2>/dev/null || date -u -d "@$started" '+%Y-%m-%d %H:%MZ' 2>/dev/null || printf '%s' "$started")
    lines="$lines$(fm_cap_line "  job $n running since $at: $command (log ${log#log=})" 400)
"
  done <<EOF
$(FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" bash "$SCRIPT_DIR/fm-job.sh" status --firstmate 2>/dev/null)
EOF
  [ -n "$lines" ] || return 0
  printf "FIRSTMATE'S OWN JOBS (bin/fm-job.sh status --firstmate; each one's end, a lost one included, arrives as a wake):\n%s" "$lines"
}

# READY TO DISPATCH: the backlog's dispatchable-now items by id, ideas left out,
# through the same tasks-axi listing the full digest uses.
print_ready_to_dispatch() {
  local path="$DATA/backlog.md" ready ids parked
  if [ ! -s "$path" ]; then
    printf 'READY TO DISPATCH: none (no backlog file).\n'
    return 0
  fi
  if ! fm_tasks_axi_backend_available "$CONFIG"; then
    printf 'READY TO DISPATCH: read data/backlog.md (the backlog is not read through tasks-axi here).\n'
    return 0
  fi
  if ! ready=$(tasks-axi ready --file "$path" 2>&1) \
    || ! parked=$(set -o pipefail; tasks-axi list --file "$path" --state queued --fields hold_kind 2>/dev/null | fm_tasks_axi_list_without_parked ids); then
    printf 'READY TO DISPATCH: the listing failed; run bin/fm-tasks-axi.sh ready.\n'
    return 0
  fi
  ids=$(printf '%s\n' "$ready" | fm_tasks_axi_ready_without_ideas "$parked" | awk '
    /^ready\[/ { rows = 1; next }
    rows && /^[[:space:]]/ { sub(/^[[:space:]]+/, ""); split($0, f, ","); print f[1]; next }
    { rows = 0 }')
  if [ -z "$ids" ]; then
    printf 'READY TO DISPATCH: none.\n'
    return 0
  fi
  printf 'READY TO DISPATCH: bin/fm-tasks-axi.sh ready shows titles\n'
  summary_group queued "$ids"
}

# SECOND MATES and PROJECTS: each second-mate route line in full (routing reads
# its scope), and the project count with where the registry is.
print_registries() {
  local routes projects=0 line
  routes=$(grep -E '^[-*][[:space:]]+' "$DATA/secondmates.md" 2>/dev/null || true)
  if [ -z "$routes" ]; then
    printf 'SECOND MATES: none registered.\n'
  else
    printf 'SECOND MATES (data/secondmates.md; route by scope):\n'
    while IFS= read -r line; do
      fm_cap_line "  $line" 400
    done <<EOF
$routes
EOF
  fi
  if [ -f "$DATA/projects.md" ]; then
    projects=$(grep -cE '^[-*][[:space:]]+' "$DATA/projects.md" 2>/dev/null || true)
    printf 'PROJECTS: %s registered (data/projects.md: read it to match a request to a project).\n' "${projects:-0}"
  else
    printf 'PROJECTS: data/projects.md is absent; session-start-recovery owns rebuilding it.\n'
  fi
  [ ! -f "$CONFIG/brief-include.md" ] \
    || printf "WORKER ADDITIONS: config/brief-include.md (in every worker's instructions; read it before writing one that touches it).\n"
}

# The away posture, after its label: the record (bin/fm-afk-contract.sh) and
# the legacy daemon flag.
print_away_posture() {
  # The away posture is the record (bin/fm-afk-contract.sh); the legacy flag
  # still marks a running daemon on the harnesses that launch one.
  # A quiet record (bin/fm-afk-contract.sh mode) is a present captain: it holds
  # nothing for a return.
  if [ -f "$STATE/.afk-contract" ]; then
    if [ "$("$SCRIPT_DIR/fm-afk-contract.sh" mode 2>/dev/null)" = quiet ]; then
      printf 'present - quiet mode recorded at %s (the captain is present and nothing is held for a return: requested actions proceed under ordinary attended authority; only an explicit /quiet off exits it)' \
        "$("$SCRIPT_DIR/fm-afk-contract.sh" field entered 2>/dev/null || printf unknown)"
    else
      printf 'present - away posture recorded at %s (hold-for-return only; bin/fm-afk-contract.sh readback for the mandate)' \
        "$("$SCRIPT_DIR/fm-afk-contract.sh" field entered 2>/dev/null || printf unknown)"
    fi
    if [ -e "$STATE/.afk" ]; then
      if [ "$AFK_MODE" = quiet ]; then
        printf '; the quiet daemon owns the watcher.\n'
      else
        printf '; the away daemon owns the watcher.\n'
      fi
    else
      printf '; no daemon runs, the ordinary supervision session continues.\n'
    fi
  elif [ -e "$STATE/.afk" ]; then
    if [ "$AFK_MODE" = quiet ]; then
      printf 'present - quiet-mode supervision is active; the daemon owns the watcher, only an explicit /quiet off exits it (legacy flag with no posture record).\n'
    else
      printf 'present - away-mode supervision is active; the daemon owns the watcher (legacy flag with no posture record).\n'
    fi
  else
    printf 'absent\n'
  fi
}

# Public commitments made through the myfirstmate relay. A promise to reply in a
# public thread must survive compaction and restart, so it is surfaced from disk
# here rather than from conversation memory. fm-public-followup-lib.sh owns both
# gates: a home that never opted into the relay runs one [ -f ] test, prints no
# subsection, and never reaches fm-public-followup.sh.
print_public_commitments() {
  if fm_pf_relay_active "$FM_HOME" \
    && { fm_pf_has_registrations "$STATE" || fm_pf_has_events "$STATE"; }; then
    PUBLIC_FOLLOWUP=$("$SCRIPT_DIR/fm-public-followup.sh" pending 2>/dev/null) || PUBLIC_FOLLOWUP=
    if [ -n "$PUBLIC_FOLLOWUP" ]; then
      subsection "Public commitments"
      printf '%s\n' "$PUBLIC_FOLLOWUP"
      printf '\nEach line is a public loop this home still holds: a reply still owed, or an open loop with nothing owed.\n'
      printf 'Reconcile terminal results with %s/bin/fm-public-followup.sh consume, then deliver a ready one with\n' "$FM_ROOT"
      printf '%s/bin/fm-public-followup.sh deliver <id>. Hand a delivered loop on with rechain, or close it with\n' "$FM_ROOT"
      printf '%s/bin/fm-public-followup.sh retire <id> --reason "...". Load fmx-respond for the procedure.\n' "$FM_ROOT"
    fi
  fi
}

# A locked full start records that it finished, which is what lets a later
# compaction re-emit instead of starting over, and its AGENTS.md baseline.
record_session_start_completion() {
  if [ "$READ_ONLY" -eq 0 ] && [ "$REEMIT" -eq 0 ]; then
    COMPLETION_RECORDED=0
    COMPLETION_PID=$(cat "$STATE/.lock" 2>/dev/null || true)
    fm_session_pid_valid "$COMPLETION_PID" || COMPLETION_PID=
    COMPLETION_TMP=$(mktemp "$STATE/.session-start-complete.XXXXXX" 2>/dev/null || true)
    if [ -n "$COMPLETION_PID" ] && [ -n "$COMPLETION_TMP" ] \
      && printf '%s\n' "$COMPLETION_PID" > "$COMPLETION_TMP" 2>/dev/null \
      && mv -f "$COMPLETION_TMP" "$COMPLETION_FILE" 2>/dev/null; then
      COMPLETION_RECORDED=1
    else
      [ -z "$COMPLETION_TMP" ] || rm -f "$COMPLETION_TMP" 2>/dev/null || true
      printf '\nSESSION_START_COMPLETION: not recorded - the next compaction will run a full startup.\n'
    fi
    if [ "$SESSION_SOURCE" = startup ] && [ "$COMPLETION_RECORDED" -eq 1 ] && [ -n "$AGENTS_START_HASH" ]; then
      if ! write_agents_baseline "$COMPLETION_PID" "$AGENTS_START_HASH"; then
        printf '\nSESSION_START_AGENTS_BASELINE: not recorded - a later supported rebuild will re-emit AGENTS.md.\n'
      fi
    fi
  fi
}

# TRIAL to 13 Dec 2026: the captain's answers of the last 24 hours, newest
# first, within 1,200 characters (bin/fm-captain-hold.sh answered --recent owns
# the list), so a new session does not ask him again what he settled in the one
# before. The 6 Dec session-coherence investigation recommended it as a
# one-week trial, measured by the new-session check; after 13 Dec remove it, or
# keep it and drop this note. Silent when he answered nothing, or when the
# backlog cannot be read.
print_recent_answers() {
  local answers
  answers=$("$SCRIPT_DIR/fm-captain-hold.sh" answered --recent 24 --max-chars 1200 2>/dev/null) || return 0
  [ -z "$answers" ] || printf '\n%s\n' "$answers"
}

# One line naming the standing reset carve-outs (config/reset-carve-outs): how
# each account is treated, when that stops, and the captain's words, so a new
# session checks them before sizing and never mistakes a carved-out account's
# high score for a bug; nothing when no entry is recorded. The digest reads
# T3's saved readings only and is bounded here, so it never holds up a
# session's start. Both the full digest and the summary print it.
print_carve_outs() {
  local line
  line=$(fm_run_timed "$ENDPOINT_TIMEOUT" env FM_HOME="$FM_HOME" FM_CONFIG_OVERRIDE="$CONFIG" \
    "$SCRIPT_DIR/fm-reset-carve-out.sh" digest 2>&1) || line="RESET CARVE-OUTS: could not read config/reset-carve-outs: ${line:-no reason given}"
  [ -z "$line" ] || printf '%s\n' "$line"
}

# The rest of the summary, after the supervision arguments are known. The
# SUMMARY note in this file's header owns this order: every line a session
# relies on first, then what waits, then the fleet.
print_summary_tail() {
  stage state
  "$SCRIPT_DIR/fm-supervision-instructions.sh" "${SUPERVISION_ARGS[@]}" --state-line \
    || printf 'SUPERVISION: the state could not be read (bin/fm-supervision-instructions.sh --state-line failed); run bin/fm-supervision-instructions.sh for the full protocol before supervising.\n'
  printf 'AWAY: '
  print_away_posture
  print_carve_outs

  stage network-checks
  printf 'NETWORK CHECKS: '
  if [ "$READ_ONLY" -eq 1 ]; then
    printf 'skipped (read-only session); the session holding the lock runs them.\n'
  else
    "$SCRIPT_DIR/fm-startup-network.sh" harvest --pid $$ 2>&1 || true
  fi

  stage waiting
  if [ -n "$BOOT_OUT" ]; then
    printf 'BOOTSTRAP:\n%s\n' "$BOOT_OUT"
  else
    printf 'BOOTSTRAP: silent - all good.\n'
  fi
  [ -z "$SUMMARY_T3_OUT" ] || printf 'T3 RESTART:\n%s\n' "$SUMMARY_T3_OUT"
  if [ -n "$WAKE_PREVIEW_OUT" ]; then
    printf '\n'
    print_wake_preview "$WAKE_PREVIEW_OUT"
  fi
  print_recent_answers

  stage fleet-state
  printf '\n'
  print_work_under_way
  printf '  (state of one task: bin/fm-crew-state.sh <id>; the backlog: bin/fm-tasks-axi.sh list)\n'
  print_own_jobs
  print_ready_to_dispatch
  print_public_commitments

  stage previous-dialog
  PREV_KEY=
  if [ "$SESSION_SOURCE" != compact ]; then
    PREV_KEY=$("$SCRIPT_DIR/fm-host-mirror.sh" previous 2>/dev/null) || PREV_KEY=
  fi
  if [ -n "$PREV_KEY" ]; then
    printf "PREVIOUS DIALOG: read it only if the captain's first message refers to something it does not quote: FM_HOME=%q %q dialog %q\n" \
      "$FM_HOME" "$SCRIPT_DIR/fm-host-mirror.sh" "$PREV_KEY"
  fi

  stage context
  print_registries
  if [ -e "$CONFIG/pr-follow" ]; then
    printf 'PR following is enabled: for follow or unfollow requests, read %s/docs/configuration.md (Explicit PR follows).\n' "$FM_ROOT"
  fi
}

AGENTS_START_HASH=
if [ "$REEMIT" -eq 0 ] && [ "$SESSION_SOURCE" = startup ]; then
  AGENTS_START_HASH=$(hash_file_sha256 "$FM_ROOT/AGENTS.md" 2>/dev/null || true)
fi

# --- 1. lock -----------------------------------------------------------
# Taken before anything prints, so the rules check below can use its verdict
# and the summary is chosen before its header is.
stage lock
LOCK_OUT=$("$SCRIPT_DIR/fm-lock.sh" 2>&1)
LOCK_RC=$?
READ_ONLY=0
[ "$LOCK_RC" -eq 0 ] || READ_ONLY=1
RULES_LINE=
[ "$SUMMARY_CANDIDATE" -eq 0 ] || check_always_loaded_rules
[ "$SUMMARY" -eq 0 ] || stage_list "$SESSION_START_SUMMARY_STAGES"

if [ "$SUMMARY" -eq 1 ]; then
  if [ "$REEMIT" -eq 1 ]; then
    printf 'SESSION START (CONTEXT RE-EMIT) - %s: this session took the helm at its own startup and only lost its context, so the sweeps startup ran are not repeated; queued wakes are still this turn'"'"'s to drain.\n' "$FM_HOME"
  else
    printf 'SESSION START - %s\n' "$FM_HOME"
  fi
elif [ "$REEMIT" -eq 1 ]; then
  # First in the output on purpose: a harness that spills a large hook output
  # delivers only a short head inline (Claude: about 2,000 characters), so this
  # cue is the part that must survive a spill the pointers below did not prevent.
  printf 'RE-EMIT CUE: this re-emit prints each bulky section as a pointer to its file, so it\n'
  printf 'stays small. Read a pointed file only when this turn needs that section. If the harness\n'
  printf 'still saved this output to a file, read that file through its WAKE QUEUE section first.\n'
  section "SESSION START (CONTEXT RE-EMIT) - $FM_HOME"
  printf 'This session already took the helm at its own startup and has only lost its\n'
  printf 'context. Lock ownership is re-verified and the durable records below are\n'
  printf 'reprinted or pointed to, but the sweeps startup already reconciled - project clone refresh,\n'
  printf 'secondmate convergence and liveness, pending remote handoff\n'
  printf 'retry, X-mode artifact writes, and stale Herdr child cleanup - are NOT repeated.\n'
  printf 'Queued wakes ARE still drained: they arrived after startup and are this turn work.\n'
else
  section "SESSION START - $FM_HOME"
fi
[ "$SUMMARY" -eq 1 ] || subsection "LOCK"
if [ "$SUMMARY" -eq 1 ]; then
  printf '%s\n' "$LOCK_OUT" | sed 's/^/LOCK: /'
else
  printf '%s\n' "$LOCK_OUT"
fi
if [ "$READ_ONLY" -eq 1 ] && [ "$SUMMARY" -eq 1 ]; then
  printf 'READ-ONLY SESSION: fleet lock ownership was not verified, so this session skipped every mutating step and must not spawn, steer, merge, drain, or otherwise change fleet state until that resolves.\n'
elif [ "$READ_ONLY" -eq 1 ]; then
  BAR='●━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━'
  {
    printf '%s\n' "$BAR"
    printf '●  READ-ONLY SESSION - FLEET LOCK OWNERSHIP WAS NOT VERIFIED\n'
    printf '●  %s\n' "$LOCK_OUT"
    printf '●  Skipping every mutating step: stale Herdr child cleanup,\n'
    printf '●  secondmate convergence, secondmate liveness, pending remote handoff retry,\n'
    printf '●  X-mode artifacts, fleet sync, and wake-queue drain. Detect-only bootstrap\n'
    printf '●  diagnostics and the rest of this read-only-safe digest still ran below.\n'
    printf '●  Operate read-only until this resolves - do not spawn, steer, merge, or\n'
    printf '●  otherwise mutate fleet state from this session.\n'
    printf '%s\n' "$BAR"
  }
fi
REBUILDING_SESSION_PID=$(fm_harness_ancestry_pid 2>/dev/null || true)
print_agents_refresh_if_required "$REBUILDING_SESSION_PID"

# --- 1b. home role -------------------------------------------------------
# This home's firstmate-repository role: user/operator unless an explicit
# local or receipt-proven inherited grant says otherwise (bin/fm-role-lib.sh).
# Purely local resolution - no network, no gh call.
stage role
if [ "$SUMMARY" -eq 1 ]; then
  printf 'ROLE: '
else
  subsection "HOME ROLE"
fi
FM_HOME="$FM_HOME" FM_CONFIG_OVERRIDE="$CONFIG" "$SCRIPT_DIR/fm-role.sh" report 2>/dev/null \
  || printf 'fm-role: unknown (bin/fm-role.sh report failed)\n'

if [ "$READ_ONLY" -eq 0 ]; then
  record_t3_main_thread
  if [ "$REEMIT" -eq 0 ]; then
    rm -f "$COMPLETION_FILE" 2>/dev/null || true
  fi
  fm_trace_context_session_start "$CONFIG" "$STATE/.trace-context-effective"
  # A full locked start publishes this home's current structured summary.
  # Publication is side-band and best-effort, so it can never change the
  # session-start result. A context re-emit is not another session start.
  if [ "$REEMIT" -eq 0 ]; then
    "$SCRIPT_DIR/fm-home-summary-refresh.sh" --best-effort || true
  fi
  # Every network call and the potentially slow inactive-outcome startup scan
  # are launched HERE, detached and bounded, so they run concurrently with the
  # whole digest below instead of in front of it. Step 7 harvests whatever has
  # finished, without ever waiting.
  # --reemit passes --locked 0 for the same reason it runs bootstrap detect-only:
  # this process already ran the mutating sweeps at its own startup, so only the
  # read-only GitHub-auth probe is owed. A read-only session starts nothing at
  # all: it holds no mutation authority for the sweeps, and it must not spawn,
  # steer, or merge anyway, so it has no action left for an auth verdict to gate.
  NETWORK_STAGE_LOCKED=1
  [ "$REEMIT" -eq 0 ] || NETWORK_STAGE_LOCKED=0
  "$SCRIPT_DIR/fm-startup-network.sh" start \
    --locked "$NETWORK_STAGE_LOCKED" --harvest-pid $$ >/dev/null 2>&1 || true
  # The rule check's skill marks describe what the context held before this
  # start or compaction, so they go (bin/fm-rule-pretool-check.sh owns them).
  "$SCRIPT_DIR/fm-rule-pretool-check.sh" --reset --state-dir "$STATE" >/dev/null 2>&1 || true
fi
# A rule check that cannot run lets every command through, so prove it here;
# only a failure prints, as a RULE_CHECK line in the BOOTSTRAP section.
RULE_CHECK_OUT=$("$SCRIPT_DIR/fm-rule-pretool-check.sh" --self-test 2>&1) || true

if [ "$SUMMARY_CANDIDATE" -eq 1 ]; then
  stage rules
  printf '%s\n' "$RULES_LINE"
fi

# --- 2. bootstrap --------------------------------------------------------
# FM_BOOTSTRAP_NETWORK=skip on every path: bootstrap's own network half is what
# the deferred stage above is running right now, and running it twice would both
# re-block this digest and race the worker's sweeps against themselves.
stage bootstrap
[ "$SUMMARY" -eq 1 ] || subsection "BOOTSTRAP"
if [ "$READ_ONLY" -eq 1 ]; then
  BOOT_OUT=$(FM_BOOTSTRAP_DETECT_ONLY=1 FM_BOOTSTRAP_NETWORK=skip \
    FM_TASKS_AXI_COMPATIBLE="$TASKS_AXI_COMPATIBLE" \
    FM_TASKS_AXI_CHECK_REASON="$TASKS_AXI_CHECK_REASON" "$SCRIPT_DIR/fm-bootstrap.sh" 2>&1)
elif [ "$REEMIT" -eq 1 ]; then
  BOOT_OUT=$(FM_BOOTSTRAP_DETECT_ONLY=1 FM_BOOTSTRAP_LOCKED=1 FM_BOOTSTRAP_NETWORK=skip \
    FM_TASKS_AXI_COMPATIBLE="$TASKS_AXI_COMPATIBLE" \
    FM_TASKS_AXI_CHECK_REASON="$TASKS_AXI_CHECK_REASON" "$SCRIPT_DIR/fm-bootstrap.sh" 2>&1)
else
  BOOT_OUT=$(
    "$SCRIPT_DIR/fm-herdr-session-cleanup.sh" 2>&1 || true
    FM_BOOTSTRAP_NETWORK=skip FM_TASKS_AXI_COMPATIBLE="$TASKS_AXI_COMPATIBLE" \
      FM_TASKS_AXI_CHECK_REASON="$TASKS_AXI_CHECK_REASON" \
      "$SCRIPT_DIR/fm-bootstrap.sh" 2>&1
  )
fi
[ -z "$RULE_CHECK_OUT" ] || BOOT_OUT="${BOOT_OUT:+$BOOT_OUT
}$RULE_CHECK_OUT"
if [ "$SUMMARY" -eq 1 ]; then
  : # printed after the state lines (print_summary_tail)
elif [ -n "$BOOT_OUT" ]; then
  printf '%s\n' "$BOOT_OUT"
else
  printf '(silent - all good)\n'
fi

# --- 3. wake-queue ---------------------------------------------------------
# The inactive-outcome startup scan runs in the deferred worker launched above,
# where its potentially slow current-state reads cannot block this digest. It
# publishes findings through the same durable queue previewed here; the
# watcher's separate 900-second cadence remains unchanged.
# The header's WAKE QUEUE note owns what this stage does and why. The preview's
# OPEN DECISIONS section remains actionable even when the queue is empty
# (AGENTS.md sections 3 and 8).
# The preview also runs fm-guard.sh internally on the locked path, so the
# tangle/watcher-liveness alarms land right here too, ahead of the bulk digest
# below. The read-only path never touches the queue because it lacks mutation
# authority, and another session may be actively handling it. It still runs
# fm-guard.sh directly with non-mutating advisory text, so the same alarms
# surface without repair commands.

# Sets WAKE_DEAD_WATCHER to the dead holder's pid when this start took the
# watcher singleton over. The bound is the watcher's own startup bound, so a
# held marker lock costs this digest no more than it costs a watcher start.
WAKE_DEAD_WATCHER=
take_over_dead_watcher_lock() {
  local lock="$STATE/.watch.lock" pid bound=${FM_WATCHER_STARTUP_LOCK_BOUND:-60}
  [ -e "$lock" ] || [ -L "$lock" ] || return 0
  pid=$(cat "$lock/pid" 2>/dev/null || true)
  ! fm_lock_holder_alive "$lock" "$pid" || return 0
  case "$bound" in ''|*[!0-9]*) bound=60 ;; *) bound=$((10#$bound)) ;; esac
  fm_lock_try_acquire "$lock" "$bound" || return 0
  WAKE_DEAD_WATCHER=${FM_LOCK_RECOVERED_PID:-}
  fm_lock_release "$lock"
}

wake_summary_value() {  # <summary-file> <key>
  sed -n "s/^$2=//p" "$1" 2>/dev/null | head -n 1
}

# Words for "<n> <thing>", plural when it is not one.
wake_count_words() {  # <n> <singular> <plural>
  if [ "$1" -eq 1 ]; then printf '1 %s' "$2"; else printf '%s %s' "$1" "$3"; fi
}

stage wake-queue
if [ "$SUMMARY" -eq 1 ]; then
  printf 'WAKE QUEUE: '
else
  subsection "WAKE QUEUE"
fi
SUMMARY_T3_OUT=
WAKE_PREVIEW_OUT=
if [ "$READ_ONLY" -eq 1 ]; then
  QLEN=0
  [ -s "$STATE/.wake-queue" ] && QLEN=$(grep -c . "$STATE/.wake-queue" 2>/dev/null || printf '0')
  printf 'skipped (read-only session) - %s record(s) remain queued because this session lacks verified fleet-lock ownership.\n' "$QLEN"
  GUARD_OUT=$(FM_GUARD_READ_ONLY=1 "$SCRIPT_DIR/fm-guard.sh" 2>&1)
  [ -n "$GUARD_OUT" ] && printf '%s\n' "$GUARD_OUT"
else
  FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" "$SCRIPT_DIR/fm-branch-outcome.sh" seed-tail >/dev/null 2>&1 || true
  BRANCH_REPLAY_OUT=
  # Pi supervision-branch recovery, locked path only: clear leases whose
  # supervising session died, and surface outcomes the branch stored durably
  # that never reached main (docs/pi-supervision-branch.md). Gated to the
  # pi/pi-signed primary so a non-Pi home runs neither step - homes on any
  # other harness stay entirely untouched (captain-decided criterion).
  if [ "$PRIMARY_HARNESS" = pi ] || [ "$PRIMARY_HARNESS" = pi-signed ]; then
    FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" "$SCRIPT_DIR/fm-lease.sh" sweep 2>/dev/null || true
    BRANCH_REPLAY_OUT=$(FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" \
      "$SCRIPT_DIR/fm-branch-outcome.sh" startup-replay 2>&1) || BRANCH_REPLAY_OUT=
  fi
  take_over_dead_watcher_lock
  WAKE_SUMMARY=$(mktemp "${TMPDIR:-/tmp}/fm-wake-preview.XXXXXX" 2>/dev/null) || WAKE_SUMMARY=
  DRAIN_OUT=
  if [ -n "$WAKE_SUMMARY" ]; then
    if [ "$SUMMARY" -eq 1 ]; then
      DRAIN_OUT=$("$SCRIPT_DIR/fm-wake-drain.sh" --preview "$WAKE_SUMMARY" --compact 2>&1) || true
    else
      DRAIN_OUT=$("$SCRIPT_DIR/fm-wake-drain.sh" --preview "$WAKE_SUMMARY" 2>&1) || true
    fi
  fi
  WAKE_ROWS=$(wake_summary_value "$WAKE_SUMMARY" rows)
  WAKE_UNUSABLE=$(wake_summary_value "$WAKE_SUMMARY" unusable)
  WAKE_UNREAD=$(wake_summary_value "$WAKE_SUMMARY" unread)
  WAKE_BACKSTOP=$(wake_summary_value "$WAKE_SUMMARY" backstop)
  WAKE_CAPTAIN=$(wake_summary_value "$WAKE_SUMMARY" captain)
  WAKE_INBOX=$(wake_summary_value "$WAKE_SUMMARY" inbox)
  WAKE_COMPLETE=$(wake_summary_value "$WAKE_SUMMARY" complete)
  WAKE_RECOVERY=$(wake_summary_value "$WAKE_SUMMARY" recovery)
  WAKE_GENERATION=$(wake_summary_value "$WAKE_SUMMARY" generation)
  [ -z "$WAKE_SUMMARY" ] || rm -f "$WAKE_SUMMARY" 2>/dev/null || true
  WAKE_DOWNTIME_NOTE=
  [ -z "$WAKE_DEAD_WATCHER" ] \
    || WAKE_DOWNTIME_NOTE=" The previous watcher (pid $WAKE_DEAD_WATCHER) had died without releasing its lock; session start took the lock over."
  case "$WAKE_ROWS:$WAKE_UNUSABLE:$WAKE_UNREAD:$WAKE_BACKSTOP:$WAKE_CAPTAIN:$WAKE_INBOX" in
    *[!0-9:]*|:*|*::*|*:) WAKE_WAITING= ;;
    *) WAKE_WAITING=$((WAKE_ROWS + WAKE_UNUSABLE + WAKE_UNREAD + WAKE_BACKSTOP + WAKE_CAPTAIN + WAKE_INBOX)) ;;
  esac
  if [ -z "$WAKE_WAITING" ] || [ "$WAKE_COMPLETE" != 1 ]; then
    printf 'The wake queue could not be checked completely: run bin/fm-wake-drain.sh now, handle what it presents, then run the acknowledgement it prints.%s\n' \
      "$WAKE_DOWNTIME_NOTE"
  elif [ "$WAKE_WAITING" -gt 0 ]; then
    WAKE_PARTS=
    [ "$WAKE_ROWS" -eq 0 ] || WAKE_PARTS="$WAKE_PARTS, $(wake_count_words "$WAKE_ROWS" 'queued wake' 'queued wakes')"
    [ "$WAKE_UNUSABLE" -eq 0 ] || WAKE_PARTS="$WAKE_PARTS, $(wake_count_words "$WAKE_UNUSABLE" 'unusable queue row' 'unusable queue rows')"
    [ "$WAKE_UNREAD" -eq 0 ] || WAKE_PARTS="$WAKE_PARTS, $(wake_count_words "$WAKE_UNREAD" 'unread status line' 'unread status lines')"
    [ "$WAKE_BACKSTOP" -eq 0 ] || WAKE_PARTS="$WAKE_PARTS, $(wake_count_words "$WAKE_BACKSTOP" 'uncovered task outcome' 'uncovered task outcomes')"
    [ "$WAKE_CAPTAIN" -eq 0 ] || WAKE_PARTS="$WAKE_PARTS, $(wake_count_words "$WAKE_CAPTAIN" 'task with captain outcomes' 'tasks with captain outcomes')"
    [ "$WAKE_INBOX" -eq 0 ] || WAKE_PARTS="$WAKE_PARTS, $(wake_count_words "$WAKE_INBOX" 'unacknowledged inbox note' 'unacknowledged inbox notes')"
    printf '%s waiting (%s): run bin/fm-wake-drain.sh now, handle them, then run the acknowledgement it prints. The lines below are a preview that marks nothing as presented.%s\n' \
      "$WAKE_WAITING" "${WAKE_PARTS#, }" "$WAKE_DOWNTIME_NOTE"
  else
    WAKE_SETTLED=none
    case "$WAKE_RECOVERY" in
      pending:*|announced:*)
        if [ -e "$STATE/.afk" ] \
          || { [ -f "$STATE/.afk-contract" ] && [ "$("$SCRIPT_DIR/fm-afk-contract.sh" mode 2>/dev/null)" != quiet ]; }; then
          WAKE_SETTLED=away
        else
          WAKE_SETTLED=no
          case "$WAKE_GENERATION" in
            ''|*[!A-Za-z0-9._-]*) ;;
            *)
              "$SCRIPT_DIR/fm-wake-drain.sh" --ack-through 0 --recovery-generation "$WAKE_GENERATION" >/dev/null 2>&1 || true
              fm_recovery_marker_snapshot "$STATE/.watcher-down" || true
              [ "${FM_RECOVERY_MARKER_TOKEN%%:*}" != acked ] || WAKE_SETTLED=yes
              ;;
          esac
        fi
        ;;
    esac
    case "$WAKE_SETTLED" in
      yes) printf 'Nothing is waiting.%s Session start acknowledged the open recovery episode, so no follow-up wake is owed for it.\n' "$WAKE_DOWNTIME_NOTE" ;;
      away) printf 'Nothing is waiting.%s The open recovery episode is left to the away or quiet supervision that owns the watcher here.\n' "$WAKE_DOWNTIME_NOTE" ;;
      no) printf 'Nothing is waiting.%s The open recovery episode could not be acknowledged, so the watcher will raise it: run bin/fm-wake-drain.sh then, handle what it presents, and run the acknowledgement it prints.\n' "$WAKE_DOWNTIME_NOTE" ;;
      *) printf 'Nothing is waiting.%s\n' "$WAKE_DOWNTIME_NOTE" ;;
    esac
  fi
  WAKE_PREVIEW_OUT=$BRANCH_REPLAY_OUT
  [ -z "$DRAIN_OUT" ] || WAKE_PREVIEW_OUT="${WAKE_PREVIEW_OUT:+$WAKE_PREVIEW_OUT
}$DRAIN_OUT"
  [ "$SUMMARY" -eq 1 ] || print_wake_preview "$WAKE_PREVIEW_OUT"
  # A home signed in to T3 Code recovers the T3 workers a server restart ended
  # (bin/fm-t3-restart.sh owns detection and recovery); silent unless the
  # server restarted since this home last recorded it. Other homes run nothing.
  if [ -e "$CONFIG/t3code-token" ] || [ -L "$CONFIG/t3code-token" ]; then
    T3_RESTART_OUT=$(fm_run_timed "$T3_RESTART_TIMEOUT" env FM_HOME="$FM_HOME" \
      FM_STATE_OVERRIDE="$STATE" FM_CONFIG_OVERRIDE="$CONFIG" \
      "$SCRIPT_DIR/fm-t3-restart.sh" recover 2>&1) \
      || T3_RESTART_OUT="${T3_RESTART_OUT:+$T3_RESTART_OUT
}t3-restart: recovery stopped before it finished; rerun bin/fm-t3-restart.sh recover"
    if [ -n "$T3_RESTART_OUT" ] && [ "$SUMMARY" -eq 1 ]; then
      SUMMARY_T3_OUT=$T3_RESTART_OUT
    elif [ -n "$T3_RESTART_OUT" ]; then
      subsection "T3 RESTART"
      printf '%s\n' "$T3_RESTART_OUT"
    fi
  fi
fi

# --- 4. supervision operating instructions ----------------------------------
stage supervision-instructions
AFK_PRESENT=0
[ -e "$STATE/.afk" ] && AFK_PRESENT=1
AFK_MODE=$(fm_afk_mode "$STATE")
X_MODE_PRESENT=0
[ -f "$CONFIG/x-mode.env" ] && X_MODE_PRESENT=1

if [ "$PRIMARY_HARNESS" = pi ] || [ "$PRIMARY_HARNESS" = pi-signed ]; then
  PI_EXT="$FM_ROOT/.pi/extensions/fm-primary-pi-watch.ts"
  PI_TURNEND_EXT="$FM_ROOT/.pi/extensions/fm-primary-turnend-guard.ts"
  PI_WATCH_MARKER="$STATE/.pi-watch-extension-loaded"
  PI_TURNEND_MARKER="$STATE/.pi-turnend-extension-loaded"
  PI_LOCK="$STATE/.lock"
  PI_RESTART_COMMAND=$PRIMARY_HARNESS
  [ "$PRIMARY_HARNESS" != pi ] || PI_RESTART_COMMAND='plain pi'
  PI_WATCH_VERSION=$(fm_pi_extension_version "$PI_EXT" || printf '')
  PI_TURNEND_VERSION=$(fm_pi_extension_version "$PI_TURNEND_EXT" || printf '')
  if ! fm_pi_extension_loaded "$PI_WATCH_MARKER" "$PI_WATCH_VERSION" "$PI_LOCK" active \
    || ! fm_pi_extension_loaded "$PI_TURNEND_MARKER" "$PI_TURNEND_VERSION" "$PI_LOCK"; then
    printf 'PI_WATCH_EXTENSION: not loaded - approve Pi project trust once per clone, then restart %s so %s and %s auto-load for turn-end guard and background wake coverage; use -e %s -e %s only if project hooks are not trusted\n' "$PI_RESTART_COMMAND" "$PI_TURNEND_EXT" "$PI_EXT" "$PI_TURNEND_EXT" "$PI_EXT"
  fi
fi
# omp (Oh My Pi) has no project-trust gate: it auto-discovers <cwd>/.omp/extensions
# with no dialog, so the only ways both tracked primary extensions fail to load
# are a session started outside this home, an extension disabled in the omp
# config, or a build older than the tracked file. The markers carry the loaded
# build plus the loading pid, exactly as the Pi ones do (bin/fm-wake-lib.sh).
if [ "$PRIMARY_HARNESS" = omp ]; then
  OMP_EXT="$FM_ROOT/.omp/extensions/fm-primary-omp-watch.ts"
  OMP_TURNEND_EXT="$FM_ROOT/.omp/extensions/fm-primary-turnend-guard.ts"
  OMP_WATCH_MARKER="$STATE/.omp-watch-extension-loaded"
  OMP_TURNEND_MARKER="$STATE/.omp-turnend-extension-loaded"
  OMP_LOCK="$STATE/.lock"
  OMP_WATCH_VERSION=$(fm_pi_extension_version "$OMP_EXT" || printf '')
  OMP_TURNEND_VERSION=$(fm_pi_extension_version "$OMP_TURNEND_EXT" || printf '')
  if ! fm_pi_extension_loaded "$OMP_WATCH_MARKER" "$OMP_WATCH_VERSION" "$OMP_LOCK" \
    || ! fm_pi_extension_loaded "$OMP_TURNEND_MARKER" "$OMP_TURNEND_VERSION" "$OMP_LOCK"; then
    OMP_HOME_PHYS=$(cd -P "$FM_HOME" 2>/dev/null && pwd -P || printf '%s' "$FM_HOME")
    OMP_ROOT_PHYS=$(cd -P "$FM_ROOT" 2>/dev/null && pwd -P || printf '%s' "$FM_ROOT")
    if [ "$OMP_HOME_PHYS" = "$OMP_ROOT_PHYS" ]; then
      printf 'OMP_WATCH_EXTENSION: not loaded - restart omp with this home as its working directory so %s and %s auto-load from .omp/extensions/ for turn-end guard and background wake coverage; pass -e %s -e %s only when omp must start from another directory, never together with auto-discovery (omp loads a file named both ways twice)\n' "$OMP_TURNEND_EXT" "$OMP_EXT" "$OMP_TURNEND_EXT" "$OMP_EXT"
    else
      # shellcheck disable=SC2016  # backticks are literal text in the diagnostic
      printf 'OMP_WATCH_EXTENSION: not loaded - exit omp and relaunch through `fm <project>` (the launcher sets FM_HOME and --cwd) so %s and %s auto-load for this home; a bare omp or /resume from the firstmate checkout does not register the extensions for this home\n' "$OMP_TURNEND_EXT" "$OMP_EXT"
    fi
    # Warning only: name the cause when existing facts establish it.
    OMP_MARKER_PID=$(sed -n '2p' "$OMP_WATCH_MARKER" 2>/dev/null || true)
    OMP_CURRENT_PID=${REBUILDING_SESSION_PID:-$(sed -n '1p' "$OMP_LOCK" 2>/dev/null || true)}
    if [ -n "$OMP_MARKER_PID" ] && [ -n "$OMP_CURRENT_PID" ] && [ "$OMP_MARKER_PID" != "$OMP_CURRENT_PID" ]; then
      printf 'OMP_WATCH_CAUSE: the extension marker %s names pid %s, which is not this session (pid %s)\n' "$OMP_WATCH_MARKER" "$OMP_MARKER_PID" "$OMP_CURRENT_PID"
    fi
  fi
fi
SUPERVISION_ARGS=(--harness "$PRIMARY_HARNESS" --read-only "$READ_ONLY" --afk "$AFK_PRESENT" \
  --afk-mode "$AFK_MODE" --x-mode "$X_MODE_PRESENT")
if [ "$SUMMARY" -eq 1 ]; then
  print_summary_tail
  record_session_start_completion
  exit 0
fi
if [ "$REEMIT" -eq 1 ]; then
  section "SUPERVISION OPERATING INSTRUCTIONS - primary harness: $PRIMARY_HARNESS"
  printf 'Not reprinted in a context re-emit; print them before arming, repairing, or ending a\n'
  printf 'turn with work under way: FM_HOME=%q %q' "$FM_HOME" "$SCRIPT_DIR/fm-supervision-instructions.sh"
  printf ' %q' "${SUPERVISION_ARGS[@]}"
  printf '\n'
else
  "$SCRIPT_DIR/fm-supervision-instructions.sh" "${SUPERVISION_ARGS[@]}"
fi

# --- 5. read-once contract -------------------------------------------------
# Ahead of the two digests it governs, not after them: a truncated tail is
# exactly what drops a closing reminder, and this contract is what stops the
# next turn from re-reading everything the digest just printed. Because it now
# arrives BEFORE its subject, it also names the one condition that voids it -
# a stage that never ran, which the truncation banner names by stage.
stage read-once
section "READ-ONCE CONTRACT"
if [ "$REEMIT" -eq 1 ]; then
  cat <<'EOF'
This context re-emit prints the lock, wake queue, away posture, and network
checks in full, and every bulky section below as a one-line pointer to its file.
Read a pointed file only when this turn needs that section, never all of them
at once, and do NOT bulk-read data/backlog.md or state/*.status.
If a STARTUP TRUNCATED banner names a stage, that stage never ran: reconcile it.
EOF
else
cat <<'EOF'
Everything below is printed in full for this session start: every state/*.meta,
a compact data/backlog.md listing, a bounded tail of every state/*.status,
a pointer to the previous session's saved dialog when one was recorded,
data/projects.md, data/secondmates.md, the shared preferences and
config/brief-include.md when present, data/captain.md, data/captain-shared.md, and
data/learnings.md.
Do NOT re-read any of them after reading this digest, and do NOT bulk-read
data/backlog.md or state/*.status: re-reading everything defeats the entire
point of this command.

Go to a source directly only when:
  - this digest flagged it ABSENT (then rebuild or create it per the
    session-start-recovery skill),
  - its contents looked unparseable or corrupt,
  - an individual full status log is needed for older wake-event history, or a
    status line was capped and its tail matters (each task's full log path is
    printed with its tail),
  - a full task body is needed (bin/fm-tasks-axi.sh show <id> --full, or data/backlog.md),
  - the backlog listing disclosed omitted queued items and this turn needs them,
  - the NETWORK CHECKS section reported its checks still IN PROGRESS and this
    turn needs their verdict (bin/fm-startup-network.sh report),
  - or a STARTUP TRUNCATED banner named the stage that would have printed it, in
    which case that stage's sources were never emitted and must be reconciled.
EOF
fi

# --- 6. fleet-state digest ---------------------------------------------
# Before CONTEXT: see this file's ORDERING note. Live fleet identity is what a
# truncated tail must never take.
stage fleet-state
section "FLEET STATE"
print_backlog_compact "$DATA/backlog.md" "data/backlog.md"

subsection "Work under way (state/*.meta)"
if [ "$REEMIT" -eq 1 ]; then
  printf 'Per task, only its endpoint is reprinted in a context re-emit. Its fields are in\n'
  printf '%s/<id>.meta and its wake-EVENT history in <id>.status (bin/fm-crew-state.sh <id>\n' "$STATE"
  printf 'owns current state); read one only when this turn needs it.\n'
fi
META_FOUND=0
for meta in "$STATE"/*.meta; do
  [ -f "$meta" ] || continue
  META_FOUND=1
  id=$(basename "$meta" .meta)
  printf '\n--- %s ---\n' "$id"
  [ "$REEMIT" -eq 1 ] || cat "$meta"

  window=$(fm_meta_get "$meta" window)
  if [ -n "$window" ]; then
    backend=$(fm_backend_of_meta "$meta")
    endpoint_rc=0
    fm_session_start_worker_read "$meta" "$id" 0 >/dev/null || endpoint_rc=$?
    # Only the timeout owner's own statuses mean the read itself failed: 124 is
    # the bound firing and >=128 is a signal death. Every other nonzero status
    # is the probe's own verdict that the endpoint is gone.
    if [ "$endpoint_rc" -eq 0 ]; then
      printf 'endpoint: alive (backend=%s window=%s)\n' "$backend" "$window"
    elif [ "$endpoint_rc" -eq 124 ] || [ "$endpoint_rc" -ge 128 ]; then
      printf 'endpoint: error (backend=%s window=%s - the endpoint read died or hit its %ss bound; the digest continued past it)\n' \
        "$backend" "$window" "$ENDPOINT_TIMEOUT"
    else
      printf 'endpoint: dead (backend=%s window=%s)\n' "$backend" "$window"
    fi
  else
    printf 'endpoint: unknown (no window recorded)\n'
  fi

  status="$STATE/$id.status"
  if [ -f "$status" ]; then
    print_status_tail "$status"
  elif [ "$REEMIT" -eq 0 ]; then
    printf 'status tail: (no status file yet: %s)\n' "$status"
  fi
done
[ "$META_FOUND" -eq 1 ] || printf '(none)\n'

subsection "Orphan status logs (state/*.status without matching .meta)"
[ "$REEMIT" -eq 0 ] || printf 'Only ids are reprinted in a context re-emit; each log is %s/<id>.status.\n' "$STATE"
ORPHAN_STATUS_FOUND=0
for status in "$STATE"/*.status; do
  [ -f "$status" ] || continue
  id=$(basename "$status" .status)
  [ -f "$STATE/$id.meta" ] && continue
  ORPHAN_STATUS_FOUND=1
  printf '\n--- %s ---\n' "$id"
  print_status_tail "$status"
done
[ "$ORPHAN_STATUS_FOUND" -eq 1 ] || printf '(none)\n'

subsection "AFK"
print_away_posture

CARVE_OUTS=$(print_carve_outs)
[ -z "$CARVE_OUTS" ] || printf '\n%s\n' "$CARVE_OUTS"

print_public_commitments

# --- 7. network checks ------------------------------------------------------
# Deliberately here and not later: these lines are actionable (a stuck clone, a
# secondmate that could not be relaunched, broken GitHub auth), and the section
# after this one is the curated memory a truncated tail is meant to take first.
# Deliberately here and not earlier: this is the last point in the digest, so the
# worker started at step 1 has had the whole composition above to finish in. It
# is a NON-BLOCKING read either way - whatever the worker has published by now is
# printed, and whatever it has not is named as not yet confirmed.
stage network-checks
section "NETWORK CHECKS"
if [ "$READ_ONLY" -eq 1 ]; then
  printf 'skipped (read-only session) - GitHub authentication, project clone refresh,\n'
  printf 'secondmate liveness and convergence, and pending handoff delivery were not run.\n'
  printf 'They need the fleet lock, and this session must not spawn, steer, or merge, so it\n'
  printf 'has no action they would gate. The session holding the lock runs them.\n'
else
  "$SCRIPT_DIR/fm-startup-network.sh" harvest --pid $$ 2>&1 || true
fi

# --- 7b. previous dialog -----------------------------------------------------
# After the actionable sections and before curated memory. Only a pointer: the
# captain usually quotes what he answers, and T3 puts the quoted text into his
# message, so the dialog is read on demand. bin/fm-host-mirror.sh owns which
# session came before this one (`previous`) and how its dialog is read
# (`dialog`); the pointer names that session's key, because `previous` stops
# answering once this session has mirrored dialog of its own. A compaction's
# own summary already carries its conversation, whatever session id the
# harness keeps across it.
stage previous-dialog
PREV_KEY=
if [ "$SESSION_SOURCE" != compact ]; then
  PREV_KEY=$("$SCRIPT_DIR/fm-host-mirror.sh" previous 2>/dev/null) || PREV_KEY=
fi
if [ -n "$PREV_KEY" ]; then
  shell_quote() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }
  section "PREVIOUS DIALOG"
  printf "The session before this one saved its dialog (the captain's prompts and your final replies) in %s/.host-mirror.jsonl.\n" "$STATE"
  printf "Read it only when the captain's first message seems to answer or refer to something it does not quote.\n"
  printf "This prints that session's newest entries, oldest first; add a larger count after it to read further back:\n"
  printf '  FM_HOME=%s %s dialog %s\n' "$(shell_quote "$FM_HOME")" \
    "$(shell_quote "$SCRIPT_DIR/fm-host-mirror.sh")" "$(shell_quote "$PREV_KEY")"
fi

# --- 8. context digest -----------------------------------------------------
# Last of the bulk sections deliberately: curated memory is stable session to
# session, already governed by config/startup-memory-budget, and recoverable
# with one targeted read, so it is the cheapest thing for a truncated tail to
# take (see this file's ORDERING note).
stage context
section "CONTEXT"
print_file_or_absent "$DATA/projects.md" "data/projects.md"
print_file_or_absent "$DATA/secondmates.md" "data/secondmates.md"
# Optional, so absence prints nothing: a copy without preferences/ reads exactly
# as it did before the folder existed. The startup memory budget counts the
# same list.
for preference in $FM_STARTUP_MEMORY_PREFERENCES; do
  [ ! -f "$FM_ROOT/preferences/$preference.md" ] \
    || print_file_or_absent "$FM_ROOT/preferences/$preference.md" "preferences/$preference.md (shared; this home's private preference files win where they conflict)"
done
[ ! -f "$CONFIG/brief-include.md" ] \
  || print_file_or_absent "$CONFIG/brief-include.md" "config/brief-include.md (also in every worker's instructions)"
print_file_or_absent "$DATA/captain.md" "data/captain.md"
print_file_or_absent "$DATA/captain-shared.md" "data/captain-shared.md (shared, main-authoritative, read-only in secondmate homes)"
print_file_or_absent "$DATA/learnings.md" "data/learnings.md"
if [ -e "$CONFIG/pr-follow" ]; then
  printf 'PR following is enabled: for follow or unfollow requests, read %s/docs/configuration.md (Explicit PR follows).\n' "$FM_ROOT"
fi

# --- 9. closing reminder -----------------------------------------------
stage next-step
section "NEXT STEP"
FOLLOW_SUPERVISION="Follow the supervision operating instructions block above"
[ "$REEMIT" -eq 0 ] || FOLLOW_SUPERVISION="Print the supervision instructions with the command in the
SUPERVISION OPERATING INSTRUCTIONS section above, then follow them"
if [ "$READ_ONLY" -eq 1 ]; then
  cat <<'EOF'
This session did not acquire the fleet lock. Stay read-only: do not arm,
drain, spawn, steer, merge, or repair fleet state from here. Only a session
with verified fleet-lock ownership may perform mutable follow-up.

EOF
elif [ "$AFK_PRESENT" -eq 1 ] && [ "$AFK_MODE" = quiet ]; then
  cat <<EOF
Quiet mode is active. $FOLLOW_SUPERVISION:
load /quiet and ensure the daemon is running, because the daemon owns
watcher supervision. Ordinary captain chat does not exit it; only an
explicit /quiet off does.

EOF
elif [ "$AFK_PRESENT" -eq 1 ]; then
  cat <<EOF
Away mode is active. $FOLLOW_SUPERVISION:
load /afk and ensure the daemon is running, because the daemon owns watcher
supervision.

EOF
elif [ -f "$CONFIG/x-mode.env" ]; then
  cat <<EOF
$FOLLOW_SUPERVISION for harness '$PRIMARY_HARNESS'.
X mode is active, so the emitted block's cadence instruction applies.
This script never starts supervision itself.

EOF
else
cat <<EOF
$FOLLOW_SUPERVISION for harness '$PRIMARY_HARNESS'.
This script never starts supervision itself.

EOF
fi
cat <<'EOF'
The digest above is complete for this session start. The READ-ONCE CONTRACT
section near the top of it governs what may still be read from disk.
EOF

record_session_start_completion
exit 0
