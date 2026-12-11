#!/usr/bin/env bash
# fm-captain-hold.sh - deterministic mechanics for tasks held for the captain.
#
# The semantic policy is owned once by
# .agents/skills/captain-hold-lifecycle/SKILL.md. This script never reads
# report, visual-review, chat, or terminal prose to guess whether the captain
# owes an answer. The invoking agent decides what is genuinely waiting on the
# captain; this script supplies guarded creation, a durable record of what the
# captain actually said, the investigation completion gate, and the one
# keyed-answer intake every channel feeds.
#
# There is no separate decision type. A captain call is an ordinary backlog
# task held for the captain through this script's mandatory `hold` subcommand,
# and its identity is simply the task id. Older installs created derived
# `<origin>-decision-<key>` identities through bin/fm-decision-hold.sh; those
# rows are already plain task ids, so they keep working here unchanged, and
# the legacy inputs noted below resolve them without a migration.
# All backlog reads and mutations address the active home's configured data
# directory the way bin/fm-backlog-transition-lib.sh does, which keeps main-home
# and secondmate-home ownership aligned with the work that discovered the call.
#
# Usage:
#   fm-captain-hold.sh hold <task-id> --reason <reason> \
#     [--title <title>] [--repo <repo>] [--origin <origin-id>] [--until YYYY-MM-DD] [--key <key>] \
#     [--new-question <how it differs from the answered call it matched>]
#   fm-captain-hold.sh answered <words...> | --id <task-id> | --recent [<hours>] [--max-chars <n>]
#   fm-captain-hold.sh answer <task-id> --decision-file <path> [--release]
#   fm-captain-hold.sh pr-policy <task-id> <PR-url> <merged|closed|terminal> <close|release>
#   fm-captain-hold.sh settle-pr <task-id> <PR-url>
#   fm-captain-hold.sh answers [<legacy-origin> | --any-origin] --source <provenance>   (keyed answers on stdin)
#   fm-captain-hold.sh reconcile-requests --source-id <source-id> --source <provenance>   (task ids on stdin)
#   fm-captain-hold.sh bind <source-id> [<legacy-origin> | --any-origin]
#   fm-captain-hold.sh unbind <source-id>
#   fm-captain-hold.sh binding <source-id>
#   fm-captain-hold.sh complete <origin-id> (--none | <task-id>...)
#   fm-captain-hold.sh verify <origin-id>
#   fm-captain-hold.sh open <task-id> [--include-origin] [--identity] [--distinguish-absent]
#   fm-captain-hold.sh diverged
#   fm-captain-hold.sh follow-keys [<task-id> | --on <status-task> <key>...]
#   fm-captain-hold.sh reconcile list
#   fm-captain-hold.sh reconcile close <task-id> --evidence-file <path>
#   fm-captain-hold.sh reconcile note <task-id> --note-file <path>
#
# `hold` places an existing task under an active captain hold, or creates the
# task first when no work item exists to hold (--title required to create; the
# optional --origin records provenance in the new task's body and supplies the
# default repo from that origin's metadata). Prefer holding the work item the
# question gates over minting a new row. Creating a missing row uses
# `tasks-axi add --kind captain`: that kind is backlog metadata, and the Beads
# adapter maps it to native issue type `task`. Captain holds have no due
# semantics (`--until` is the optional hold deferral), so the create waives
# Beads `due.required` through `BD_DUE_REQUIRED` rather than inventing a due
# date or registering a `types.custom` captain issue type. The command records
# a UTC `Captain hold set:` timestamp in the task body: repeating an active
# hold preserves the existing timestamp, while re-holding released work starts
# a new lifecycle. A task already closed is refused rather than reopened.
# `--origin` also records the origin on a `Captain hold origin:` body line, which
# `complete` and `verify` check. The reason may hold parentheses and line breaks:
# tasks-axi refuses them, so `hold` escapes them where it writes the reason and
# readers decode them (bin/fm-hold-reason-lib.sh owns the encoding).
# `--until` records the captain's own deferral date through `tasks-axi hold
# --until`, so a "revisit later" answer is stored as a date instead of a live
# card. The date must come after today (local), so only the captain's own put-off
# reads as one when its date comes. A live T3 worker's card shows the hold (bin/fm-t3-crew-status.sh),
# and every hold, answer, reconcile close, key settlement, and PR settlement
# brings that card up to date.
# `--key` names the keyed status decision or blocker this call exists for, and
# the hold then follows it: the key must be open in the status log of
# --origin when one is named, else of the held task itself, and is recorded on
# a `Captain hold key: <key> on <task>` body line before the hold becomes
# visible. Repeating an active or parked hold without --key keeps its key only
# while that key is still open and the reason is unchanged (the same call, such
# as a deferral, or bin/fm-parked-pile.sh unpark bringing a parked call back); a
# new reason is a new call, so it drops the key rather than let
# the old key end a call it was not placed for. A hold that never named a key
# follows nothing and ends only by `answer`, `reconcile close`, or a PR policy.
#
# A NEW CALL HE ALREADY ANSWERED IS REFUSED. Before `hold` writes anything, a
# new call - a new task, or a held task whose reason changed - is compared with
# every call the captain has answered, in the backlog and in its Done archive
# (bin/fm-answered-calls-lib.sh owns which rows count and the wording score).
# A match at or over ANSWERED_CALL_LINE exits 3 with nothing written, printing
# each matched call's question, his recorded words, when and in which file he
# gave them, and his words on later answered rows that name it. The task's own
# id is skipped only while its row is live, so a new row under an archived
# answered call's id is refused like any repeat; even while it is live, a
# reason that is a question he answered on it (its records' `Question asked:`
# line) is refused. `--new-question <how>` lets a
# call that truly differs go ahead and records the reason, with the ids it
# matched, on a `Captain hold new question:` body line. Repeating a hold with
# its unchanged reason (a deferral, bin/fm-parked-pile.sh unpark) is the same
# call and is not checked. On a backend with no markdown backlog, or when the
# rows cannot be read, the hold goes ahead with a notice on stderr: the check
# never stands between the captain and a question.
#
# `answered` is the same search, read-only: `answered <words...>` prints the
# five answered calls that best match the words, each whole; `--id` prints
# every answered record of one task; `--recent` (a trial to 13 Dec 2026, for
# bin/fm-session-start.sh) lists his answers of the last <hours> (24), newest
# first, cut to fit --max-chars, and prints nothing when there are none. Only a
# resolution record with a `Recorded at:` time can be recent.
#
# `follow-keys` settles every hold whose recorded key the status log now closes
# with the resolve verb, however that line was written: a work item's hold
# moves to the newest other worker-raised needs-decision still open in that log
# (its words become the reason) or is released, and a decision-only row (kind
# captain) closes, each recording the resolved line as `key-released` or
# `key-closed` reconciliation evidence, never as the captain's words. A call
# the captain parked settles the same way, since nothing is left for him to
# decide, except that a released key never takes it off his pile: a parked work
# item carried to a new decision stays parked with that decision as its
# question, and one released stays parked as it was. `diverged` reports a
# parked call it could not settle. It is
# not gated on the away posture: it records no captain answer, and the call it
# ends was already settled on the status side. bin/fm-send.sh runs it after a
# --resolve-key close, limited by --on to the holds that follow the keys that
# send closed in its task's log, and bin/fm-wake-drain.sh runs the whole-home
# sweep before every presentation; with a task id it settles that one task.
# A home with no backlog, or a state directory that is not the home's own, has
# nothing to follow. See "a hold follows the key it was placed for" beside
# follow_key_one below.
#
# `answer` records the captain's exact words and resolves the call in the same
# act. It requires a non-empty captain decision file of at most 8192 bytes.
# With config/hold-answer-words present, it also refuses a file holding only
# an option selection (one letter or digit, bare, in parentheses, or followed
# by `.` or `)`, with any surrounding blanks), because the displayed option
# words must be recorded with it. It writes a resolution block while
# preserving the leading hold-set stamp until the close succeeds (the previous
# body is preserved and archived through tasks-axi --archive-body). It closes
# a question with `tasks-axi done` - or, with `--release`, lifts the hold with
# `tasks-axi unhold` so a captain-gated WORK item resumes without closing - and
# restores resolution-first body ordering, dropping a park's record line once
# the row is no longer parked. `--release` is attended-only: while
# the away-posture record exists (state/.afk-contract, or the daemon flag
# state/.afk, read as away; a quiet record is a present captain) it is refused
# before anything is written, so an unattended supervisor cannot free held work
# with its own words and then steer it; the captain releases the hold in an
# attended session. A closing answer without `--release` is not gated by
# posture. An exact retry also completes unfinished ordering normalization and
# is idempotent only when its requested close mode matches the newest record;
# a changed decision or a mode mismatch is rejected.
# A re-held task may record a new answer on top. On a task already closed outside this script,
# `answer` records the missing resolution block (the old `repair` path) only
# when the task still carries the captain-hold provenance tasks-axi preserves
# through a close, so an ordinary finished task cannot be dressed up as an
# answered captain call. A hold that expired by date (`--until` in the past) is
# still answerable: the surviving hold annotations, not tasks-axi's live
# `held:` bit, prove the captain owned it. A row in the captain's parked pile
# (hold kind parked, bin/fm-parked-pile.sh) is answered the same way, so he can
# answer or archive a parked item without bringing it back first.
#
# ONE KEYED-ANSWER INTAKE, FED BY EVERY CHANNEL.
# "A keyed answer resolves its matching captain-held task" is a single
# capability, owned here and nowhere else. `answers` reads
# `<task-id>\t<answer>\t<label>[\t<mode>]` lines on stdin and resolves each named
# task through the very same `answer` path above, so every guard applies
# identically no matter which channel the answer arrived on. The key IS the
# task id - no identity arithmetic. With config/hold-answer-words present, an
# answer that is only an option selection (surrounding blanks ignored) needs
# the label carrying the option words as the captain saw them; a missing or
# blank label reports the row `skipped:` and
# feeds nothing, because missing words are never inferred. With that same flag,
# blank labels are omitted and a non-reconciled resolution record ends with one
# `Selected answer:` line only when it holds a single-line selection: the
# displayed label when present, else the answer, else a decision that is one
# line long. A multi-line decision with no `Answer:` or `Answer as shown to
# the captain:` line has no `Selected answer:` line.
# The optional fourth field selects the close:
# empty or `done` completes the task, `release` lifts the hold so held work
# resumes; anything else is skipped. A `release` line while the away-posture
# record exists is reported as `refused:` under the same attended-only rule as
# `answer --release` and feeds nothing. A key that names no task, a task that is
# not held for the captain, or a task already closed is reported as `skipped:`
# and feeds nothing. A replayed delivery whose answer digest and requested
# close mode both match the newest record is reported `closed:` and is a no-op;
# a mode mismatch is skipped. The command exits nonzero when any key was
# skipped. `--source` is provenance text recorded in the
# durable decision, never a behavior switch: this command has no per-channel
# branch and no knowledge of chat, review decks, or any transport.
# Legacy input: an optional positional origin (or a stored concrete-origin
# binding) makes a key that names no task fall back to the old
# `<origin>-decision-<key>` identity, so an in-flight pre-collapse channel
# keeps closing its rows; `--any-origin` and the stored `(any)` marker mean
# what an absent origin means and are accepted for the same reason.
#
# RECONCILE IS RESERVED AT THIS INTAKE, NOT FILTERED IN A CHANNEL.
# The exact answer value `reconcile` means "go re-check reality", never "the
# captain answered". `answers` matches it before it reads the close mode,
# visibly refuses it, and never passes it to `answer`, so no channel and no
# card-declared mode can turn it into a close, release, or request. A separate
# `reconcile-requests` intake verifies a captured source's binding before it
# records a durable request under `state/reconcile-requests/`.
#
# `reconcile` is the verify-then-decide half. Both outcomes require the pending
# request created by the captain's board selection. `close` is the moot outcome:
# it requires the evidence that made the call moot, writes a `reconciled` resolution record
# under a `Reconciliation evidence:` label so it can never read as the
# captain's words, and closes the task. `note` is the still-active outcome: it
# appends one dated `Captain hold reconciled:` note and leaves the hold in
# place. A normal answer also retires the request because the call is settled.
# `list` is the read-only enumeration.
# docs/captain-hold-lifecycle.md owns the semantics.
#
# A channel's ONLY job is to turn whatever it received into those keyed lines
# and pipe them here. It must never map keys to tasks, build decision records,
# choose a close mode beyond what its card declared, or close anything itself.
#
# `bind`, `unbind`, and `binding` record that a captured-answer SOURCE feeds
# this intake, for any channel whose answers arrive detached from their origin
# (a process-event source id, for example). The binding is a private record
# under `state/decision-bindings/`; a source with no binding feeds nothing, so
# this whole path is opt-in per source and an unbound source behaves as if it
# did not exist. `bind` deliberately does not require the source to exist yet,
# so a channel can be bound BEFORE it is armed. The optional second argument
# exists only for legacy pre-collapse records and callers: a concrete origin is
# stored verbatim and used as the composition fallback above, and
# `--any-origin` stores the same `(any)` marker a plain `bind <source-id>`
# stores. `binding` prints the stored value verbatim and `answers` accepts it,
# so the process-event runner's feed seam is unchanged.
#
# `complete` is the shared investigation and visual-review completion gate.
# It attests, in the origin task's metadata, the reviewed inventory of
# captain-held tasks that carry the origin's unresolved captain calls.
# `--none` is an explicit semantic attestation that the just-reviewed surface
# has no unresolved captain call, and is refused while the origin still has an
# open keyed status decision. With a non-empty inventory, every listed task is
# verified durable (docs/captain-hold-lifecycle.md owns the inventory checks),
# is never the origin itself, and, when `hold --origin` recorded one, was held
# for this origin; a hold with no recorded origin is accepted on durability
# alone and named in the output; an entry already in the recorded inventory and
# not listed again that has since moved to another origin is settled once
# answered or closed there, and named in the output,
# the inventory is unioned idempotently into the metadata, and every still-open
# keyed status decision is transferred to its durable owner with a
# `captain-held [key=...]` status close naming the inventory. Later review
# passes may add ids. A post-teardown visual review can complete against the
# surviving report and tasks without recreating task state.
# `verify` is read-only and is called by scout teardown, so teardown cannot
# erase a source before this gate has succeeded: every recorded inventory
# entry must still satisfy the same durability and origin checks as `complete`,
# and no keyed status decision may be open. A call the captain parked passes
# both: it is recorded, and nothing waits on him.
# `complete` and `verify` also read an entry that markdown Done retention moved
# into the configured Done archive, where it counts only through a recorded
# resolution; apart from the answered-call check and `answered` above, no
# other subcommand reads the archive.
# Metadata compatibility: the attestation keeps the historical
# `decisions_reviewed=1` and `decision_keys=` keys, and an inventory entry that
# names no existing task resolves through the legacy `<origin>-decision-<entry>`
# identity, so pre-collapse metadata written by fm-decision-hold.sh verifies
# unchanged. An entry that exists as a task id is always that task. On the
# Beads backend an attested legacy markdown id that resolves to no task is
# accepted through the migrated row fm-hold-migration produced, found by the
# authoritative evidence first: a row whose notes carry the marker line
# "migrated from data/backlog.md id <legacy id>", alone or followed by
# " on <date>". Only when no row carries that line is the legacy id tried under
# the configured beads prefix, and that name-only guess is accepted solely for
# a single row still held for the captain; two such rows refuse rather than
# attest, and `complete` names each prefix-resolved row beside its attested
# legacy id so the guess stays auditable.
#
# `open` is the read-only predicate a mechanical closer asks before it may
# retire a task's row: is this task still an open captain call? Exit 0 means it
# is (not Done, hold kind captain), 1 means it is not, and 2 means the answer
# could not be established, so a caller that must never close a live call can
# treat "cannot tell" as its own case instead of as a no. With
# `--distinguish-absent`, an absent local task returns 3 instead of 1; a home
# with no backlog file counts as absent, because it records no captain calls.
# By default it asks about the named row alone. `--include-origin` asks
# instead whether a captain call is open FOR the task: its own row, or any
# other open captain row whose `Captain hold origin:` line (written by
# `hold --origin`) names it, as when a worker's calls are held on a separate
# captain task.
# It prints nothing on these predicate results and mutates nothing, unless
# `--identity` asks it to print the LIFECYCLE identity of the open calls it
# counted, which it does on an exit 0 only: one line of space-separated
# `<task-id>@<hold-set stamp>#<recorded-answer count>` tokens in task-id
# order. The stamp and count distinguish two successive calls on one task id:
# re-holding released work starts a new lifecycle without necessarily touching
# the task's status log, so a consumer that bounds repeated work per call
# cannot use the task id alone; the task id keeps each held row distinct.
# bin/fm-teardown.sh asks it before its automatic
# backlog close and, on 0, returns the row to Queued with its deliverable
# recorded instead (bin/fm-backlog-transition-lib.sh owns that transition), so
# holding the very work item a question gates is safe; only `answer` with the
# captain's words, evidence-backed `reconcile close`, or the opt-in PR policy
# below settles the call.
# bin/fm-watch.sh asks it with `--include-origin` when an ordinary
# crew task reaches a due stale alarm - its open backlog hold need not appear in
# the task's last status line - and on a 0 bounds repeated alarms from new pane
# hashes for the decision.
#
# `diverged` is the read-only guard over the seam between the two records of
# one captain call. See "record divergence" beside command_diverged below. It
# also reports a call whose recorded `--key` reads resolved, which only a
# follow that failed or has not yet run leaves behind.
#
# With config/hold-pr-settle present, pr-policy declares which forge events
# answer this particular hold. It adds the structured PR link and atomically
# records data/<task>/hold-pr-policy.json: schema fm-hold-pr.v1, task, url, on,
# action, fingerprint (SHA-256 of the shown reason, title without its structured
# links, hold-set timestamp and resolution count), occurrence.
# `close` asserts the task contains only the decision; `release` preserves
# unfinished work. `terminal` accepts either merge or unmerged closure.
# No policy is inferred from links or prose. Re-holding invalidates the policy,
# and editing the reason or title makes it stale; linking another PR does not.
# A parked call keeps its policy, which settles it as it would an active hold,
# except that a `release` leaves it parked, since only the captain takes an
# item off his pile; so does the same call given back by bin/fm-parked-pile.sh
# unpark: that
# re-hold keeps a policy still matching the call and moves it to the new
# hold-set stamp.
# A policy that can no longer settle is removed: silently once the task is done
# or no longer a captain hold, and with a non-zero exit naming the cause when
# the question changed or the PR ended in the other terminal state.
# A `release` policy waits while the home is away, like `answer --release`, and
# a later settle-pr applies it. Only github.com PRs supported
# by the contribution observer qualify. settle-pr reads that observer's durable,
# validated terminal evidence, never caller-supplied state or a captain answer.
# It records forge-closed/forge-released reconciliation evidence before changing
# the task, and retries interrupted settlement without duplicating the record.
# Successful settlement removes the policy after parent-channel publication.
# Removing the presence flag disables policy registration and settlement.
#
# Resolution records: the block written into the body names this script, the
# UTC time it was recorded at, the decision digest, and a `Resolution mode:` of answered, released, repaired,
# reconciled, forge-closed, forge-released, key-closed, or key-released. An
# answer's record also keeps the stored hold reason it answered on a
# `Question asked:` line, since a release clears it from the row.
# Records written by the retired fm-decision-hold.sh (routed,
# declined, answered, repaired) are recognized everywhere a record is read, so
# nothing already closed needs rewriting.
#
# Parent channel: inside a secondmate home a task held for the captain, and its
# answer, are captain-facing facts the moment they are recorded, so `hold`
# publishes `needs-decision [key=captain-hold-<task>-<n>]` and `answer` (and
# `answers`) the matching `resolved` line on the parent channel through
# bin/fm-parent-channel-lib.sh, whether or not the mate model appends anything.
# <n> is the count of resolution records the body already carries plus one, so
# a released and re-held task opens and closes a distinct parent decision with
# no new persisted state, and an exact retry republishes the same line, which
# the channel deduplicates against that key's latest line, so a hold re-dated
# back to an earlier `--until` is still delivered. A `hold --until` adds the
# structured `[until=YYYY-MM-DD]` field to that line, which the parent watcher's
# open-decision reminders read to keep the relayed key quiet until that date
# (bin/fm-watch.sh open_decision_reminder_tick). A main home has no channel and
# publishes nothing.
# The hold or answer is already durable in the backlog, so a channel that
# cannot be written is reported as `actionable:` on stderr rather than undoing
# the record; bin/fm-inactive-reconcile.sh's diagnostics name a broken binding.
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"

# shellcheck source=bin/fm-classify-lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/fm-classify-lib.sh"
# shellcheck source=bin/fm-tasks-axi-lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/fm-tasks-axi-lib.sh"
# shellcheck source=bin/fm-backlog-transition-lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/fm-backlog-transition-lib.sh"
# shellcheck source=bin/fm-wake-lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/fm-wake-lib.sh"
# shellcheck source=bin/fm-hold-reason-lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/fm-hold-reason-lib.sh"
# shellcheck source=bin/fm-answered-calls-lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/fm-answered-calls-lib.sh"
# shellcheck source=bin/fm-parent-channel-lib.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/fm-parent-channel-lib.sh"
# shellcheck source=bin/fm-afk-contract.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/fm-afk-contract.sh"

PARENT_HOLD_PUBLISHED=0
publish_parent_hold() {  # <task-id> <occurrence> <verb> <note> [until-date]
  local id=$1 occurrence=$2 verb=$3 note=$4 until=${5:-} head rc=0
  PARENT_HOLD_PUBLISHED=0
  head="$verb [key=captain-hold-$id-$occurrence]"
  [ -z "$until" ] || head="$head [until=$until]"
  fm_parent_channel_report "$FM_HOME" "$STATE" \
    "$head: captain hold $id: $(fm_parent_channel_clean_note "$note")" \
    "captain-hold-$id-$occurrence" || rc=$?
  case "$rc" in
    0|1) PARENT_HOLD_PUBLISHED=1 ;;
    *) printf 'actionable: task %s is held for the captain in this home but that did not reach the parent channel (rc=%s)\n' "$id" "$rc" >&2 ;;
  esac
}

CREW_CARD_SYNC=0
CARD_SYNC_DETACHED=0
CAPTAIN_META_LOCK=
CAPTAIN_META_LOCK_HELD=0
CAPTAIN_CONTROL_LOCK=
CAPTAIN_CONTROL_LOCK_HELD=0
captain_hold_cleanup() {
  if [ "$CAPTAIN_META_LOCK_HELD" = 1 ]; then
    fm_lock_release "$CAPTAIN_META_LOCK" || true
    CAPTAIN_META_LOCK_HELD=0
  fi
  if [ "$CAPTAIN_CONTROL_LOCK_HELD" = 1 ]; then
    fm_lock_release "$CAPTAIN_CONTROL_LOCK" || true
    CAPTAIN_CONTROL_LOCK_HELD=0
  fi
  fm_afk_contract_lock_release || true
  # After the locks, before returning: a T3 crew card follows the hold (the
  # script's header owns how), and a slow or failed sync never changes this
  # command's result; its report goes to stderr. A PR settlement runs inside
  # the bounded contribution poll, so it starts the sync detached and never
  # waits on it or mixes in its output.
  if [ "$CARD_SYNC_DETACHED" = 1 ]; then
    "$SCRIPT_DIR/fm-t3-crew-status.sh" sync </dev/null >/dev/null 2>&1 &
    return 0
  fi
  [ "$CREW_CARD_SYNC" = 0 ] || "$SCRIPT_DIR/fm-t3-crew-status.sh" sync >&2 || true
}
trap captain_hold_cleanup EXIT

usage() {
  awk '
    NR == 1 { next }
    /^#/ { sub(/^# ?/, ""); print; next }
    { exit }
  ' "$0"
}

fail() {
  printf 'fm-captain-hold: %s\n' "$*" >&2
  exit 1
}

validate_slug() {  # <label> <value>
  local label=$1 value=$2
  case "$value" in
    ''|*[!A-Za-z0-9._-]*) fail "$label must be a non-empty privacy-safe slug: $value" ;;
  esac
}

validate_one_line() {  # <label> <value>
  local label=$1 value=$2
  [ -n "$value" ] || fail "$label must not be empty"
  case "$value" in
    *$'\n'*|*$'\r'*) fail "$label must be one line" ;;
  esac
}

acquire_task_control_lock() {  # <task-id>
  CAPTAIN_CONTROL_LOCK="$STATE/.control-$1.lock"
  fm_lock_acquire_wait "$CAPTAIN_CONTROL_LOCK"
  CAPTAIN_CONTROL_LOCK_HELD=1
}

release_task_control_lock() {
  [ "$CAPTAIN_CONTROL_LOCK_HELD" = 1 ] || return 0
  fm_lock_release "$CAPTAIN_CONTROL_LOCK"
  CAPTAIN_CONTROL_LOCK_HELD=0
  CAPTAIN_CONTROL_LOCK=
}

sha256_text() {  # <text>
  if command -v shasum >/dev/null 2>&1; then
    printf '%s' "$1" | shasum -a 256 | awk '{print $1}'
  elif command -v sha256sum >/dev/null 2>&1; then
    printf '%s' "$1" | sha256sum | awk '{print $1}'
  else
    fail "shasum or sha256sum is required"
  fi
}

# The legacy derived identity older installs minted for a captain call.
# Kept only to resolve pre-collapse rows, metadata entries, and channel keys.
legacy_hold_id() {  # <origin-id> <key>
  printf '%s-decision-%s' "$1" "$2"
}

# The legacy any-origin binding marker. Slug validation rejects parentheses, so
# no real origin id or task id can collide with it.
BINDING_ANY='(any)'

DECISION_TEXT=''
DECISION_DIGEST=''

is_blank() {  # <text>
  case "$1" in *[![:space:]]*) return 1 ;; esac
  return 0
}

# Surrounding blanks never turn a bare option into its displayed words.
is_option_selection() {  # <text>
  local text=$1
  text=${text#"${text%%[![:space:]]*}"}
  text=${text%"${text##*[![:space:]]}"}
  case "$text" in
    [A-Za-z0-9]|\([A-Za-z0-9]\)|[A-Za-z0-9][.\)]) return 0 ;;
  esac
  return 1
}

load_decision() {  # <path>; sets DECISION_TEXT and DECISION_DIGEST
  local path=$1 decision
  [ -n "$path" ] || fail "--decision-file is required"
  [ -f "$path" ] || fail "decision file does not exist: $path"
  decision=$(cat "$path")
  [ -n "$decision" ] || fail "decision file must not be empty"
  [ "$(printf '%s' "$decision" | LC_ALL=C wc -c | tr -d ' ')" -le 8192 ] \
    || fail "decision file exceeds 8192 bytes"
  if [ -f "$CONFIG/hold-answer-words" ] && is_option_selection "$decision"; then
    fail "decision file contains only option $decision; include the displayed option words"
  fi
  DECISION_TEXT=$decision
  DECISION_DIGEST=$(sha256_text "$decision")
}

# Mutations address the configured data directory's backlog from its root, the
# way bin/fm-backlog-transition-lib.sh addresses every transition, so a home
# with a relocated data directory keeps one backlog. The explicit --file file
# belongs to the markdown backend only; a non-markdown backend is addressed by
# the root's own tasks-axi configuration, exactly like the transition library's
# mutate path.
tasks_axi() {
  local data file root backend
  data=$(fm_backlog_data_absolute "$DATA") || fail "data directory cannot be resolved: $DATA"
  root=$(fm_backlog_root "$data") || fail "$FM_BACKLOG_TRANSITION_ERROR"
  backend=$(fm_tasks_axi_backend "$root") || return 2
  if [ "$backend" = markdown ]; then
    file=$(fm_backlog_file "$data") || fail "$FM_BACKLOG_TRANSITION_ERROR"
    (cd "$root" && tasks-axi "$@" --file "$file")
  else
    (cd "$root" && tasks-axi "$@")
  fi
}

require_tasks_axi() {
  fm_tasks_axi_compatible || fail "compatible tasks-axi is required"
  tasks-axi hold --help 2>&1 | grep -F -- '--kind captain' >/dev/null \
    || fail "tasks-axi does not expose the captain-hold contract"
}

# Read one row into TASK_SHOW_OUTPUT; a non-zero return means the row is
# absent. A read that could not finish inside its bound is NOT absence, and
# every caller below would otherwise spend it as one - minting a duplicate task,
# skipping a keyed answer, or reporting a task that exists as missing. So the
# bound's own status stops the command instead, loudly and by name, and it
# leaves 124 intact rather than collapsing to fail's 1 so a caller running this
# inside a command substitution can still tell a wedged backend from a
# genuinely unknown id.
TASK_SHOW_OUTPUT=
task_show() {  # <id>; sets TASK_SHOW_OUTPUT
  local data status=0 reason
  data=$(fm_backlog_data_absolute "$DATA") || fail "data directory cannot be resolved: $DATA"
  TASK_SHOW_OUTPUT=$(fm_backlog_row_show "$data" "$1" --full 2>/dev/null) || status=$?
  if [ "$status" -eq 124 ]; then
    reason=${TASK_SHOW_OUTPUT%%$'\n'*}
    printf 'fm-captain-hold: %s\n' \
      "${reason:-tasks-axi show $1 exceeded its backlog read bound}" >&2
    exit 124
  fi
  return "$status"
}

# Read one row into `show`, failing with <absence-message> only when the read
# genuinely failed; a read-bound hit (124) stops the command by name instead.
# task_show must be called in THIS shell, not inside a command substitution:
# it carries the row in TASK_SHOW_OUTPUT, which a subshell cannot hand back.
task_show_or_fail() {  # <id> <absence-message>; sets show
  task_show "$1" || {
    [ "$?" -ne 124 ] || fail "the backlog backend exceeded its read bound reading $1"
    fail "$2"
  }
  show=$TASK_SHOW_OUTPUT
}

show_field() {  # <show-output> <field>
  local output=$1 field=$2
  printf '%s\n' "$output" | sed -n "s/^  $field: //p" | head -1
}

# A shown scalar field arrives as a JSON-encoded bare string, which decode_json
# accepts only where the installed JSON::PP defaults allow_nonref on. Older
# libraries default it off and reject the whole value as "must be object or
# array", so ask for it explicitly rather than inheriting the local default.
decode_shown_value() {  # <shown-field>
  local value=$1
  case "$value" in
    \"*\")
      printf '%s' "$value" | perl -MJSON::PP -e '
        local $/;
        my $value = JSON::PP->new->utf8->allow_nonref->decode(<STDIN>);
        binmode STDOUT, ":raw";
        utf8::encode($value) if utf8::is_utf8($value);
        print $value;
      '
      ;;
    *) printf '%s' "$value" ;;
  esac
}

# Decode show-encoded scalar fields and normalize the empty marker.
show_field_value() {  # <show-output> <field>
  local value
  value=$(decode_shown_value "$(show_field "$1" "$2")")
  [ "$value" != '-' ] || value=''
  printf '%s' "$value"
}

origin_exists_here() {  # <origin-id>
  [ -f "$STATE/$1.meta" ] && return 0
  [ -f "$DATA/$1/report.md" ] && return 0
  task_show "$1"
}

list_has_key() {  # <comma-list> <key>
  case ",$1," in
    *",$2,"*) return 0 ;;
    *) return 1 ;;
  esac
}

sorted_key_union() {  # <comma-list> <newline-or-space-separated-new-keys>
  local existing=$1 new=$2
  {
    printf '%s\n' "$existing" | tr ',' '\n'
    printf '%s\n' "$new" | tr ' ' '\n'
  } | sed '/^$/d' | LC_ALL=C sort -u | paste -sd, -
}

meta_value() {  # <meta> <key>
  grep "^$2=" "$1" 2>/dev/null | tail -1 | cut -d= -f2- || true
}

# A resolution record written by this script or by the retired
# fm-decision-hold.sh. Both carry the same leader-then-captain-decision shape.
body_has_resolution_record() {  # <task-body>
  case "$1" in
    *"Resolution recorded by fm-captain-hold."*"Captain decision:"*) return 0 ;;
    *"Resolution recorded by fm-decision-hold."*"Captain decision:"*) return 0 ;;
    *"Resolution recorded by fm-captain-hold."*"Reconciliation evidence:"*) return 0 ;;
  esac
  return 1
}

# The recorded decision digest of either record format, from the show-escaped
# body (multi-line bodies print as one quoted line with \n escapes). Records
# are prepended, so the first match is the newest record.
recorded_decision_digest() {  # <task-body>
  local rest=$1
  case "$rest" in
    *"Decision digest: "*) rest=${rest#*"Decision digest: "} ;;
    *) return 1 ;;
  esac
  rest=${rest%%\\n*}
  rest=${rest%%$'\n'*}
  printf '%s' "$rest"
}

# How many resolution records the shown body carries, in either record format.
resolution_record_count() {  # <task-body>
  local body
  body=$(decode_shown_value "$1") || return 1
  printf '%s\n' "$body" \
    | grep -Ec '^Resolution recorded by fm-(captain|decision)-hold\.$' || true
}

# The newest record's `Resolution mode:` value; empty for a record predating it.
recorded_resolution_mode() {  # <task-body>
  local rest=$1
  case "$rest" in
    *"Resolution mode: "*) rest=${rest#*"Resolution mode: "} ;;
    *) return 1 ;;
  esac
  rest=${rest%%\\n*}
  rest=${rest%%$'\n'*}
  printf '%s' "$rest"
}

closed_answer_replay_mode_compatible() {  # <mode> <task-body>
  case "$1" in
    answered|repaired|routed) return 0 ;;
  esac
  return 1
}

# The record's label is what keeps an evidence-backed reconciliation from
# reading as the captain's own words. Reconciliation modes carry evidence;
# answer modes carry what the captain said.
resolution_block() {  # <mode> [<stored-hold-reason>]
  local label='Captain decision:'
  local selected='' lines asked=''
  case "$1" in
    reconciled|forge-closed|forge-released|key-closed|key-released) label='Reconciliation evidence:' ;;
  esac
  [ -z "${2:-}" ] || asked="Question asked: $2"$'\n'
  printf 'Resolution recorded by fm-captain-hold.\nRecorded at: %s\nDecision digest: %s\nResolution mode: %s\n%s\n%s\n%s\n' \
    "${FM_CAPTAIN_HOLD_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}" "$DECISION_DIGEST" "$1" "$asked" "$label" "$DECISION_TEXT"
  [ -f "$CONFIG/hold-answer-words" ] || return 0
  case "$1" in
    reconciled|forge-closed|forge-released|key-closed|key-released) return 0 ;;
  esac
  # The leading newline lets one pattern find a marker that opens the text.
  lines=$'\n'$DECISION_TEXT
  case "$lines" in
    *$'\nAnswer as shown to the captain: '*)
      selected=${lines##*$'\nAnswer as shown to the captain: '} ;;
    *$'\nAnswer: '*) selected=${lines##*$'\nAnswer: '} ;;
    $'\n'*$'\n'*) ;;
    *) selected=$DECISION_TEXT ;;
  esac
  selected=${selected%%$'\n'*}
  is_blank "$selected" || printf 'Selected answer: %s\n' "$selected"
}

# A row the captain owns: held for him, or set aside in his parked pile
# (bin/fm-parked-pile.sh owns parking). A parked call is recorded and nothing
# waits on him, so the completion gate accepts it and he can still answer it.
captain_or_parked_hold() {  # <hold-kind>
  case "$1" in captain|parked) return 0 ;; esac
  return 1
}

# Durable state of one captain call: an active captain hold (annotations
# surviving even when a date gate has expired), a park, or a recorded captain
# answer.
# Without captain annotations, an open task's leading stamp can signal an
# incomplete re-hold or unfinished release normalization; the old record alone
# cannot vouch for that state. Done tasks retain their recorded resolution as
# evidence, and verify_entry_durable separately checks the stored origin.
verify_hold_durable() {  # <task-id>
  local id=$1 show state hold_kind body archived_status
  task_show "$id" || {
    [ "$?" -ne 124 ] || fail "the backlog backend exceeded its read bound reading $id"
    task_show_archived "$id" || {
      archived_status=$?
      [ "$archived_status" -ne 124 ] || exit 124
      fail "captain-held task $id is absent from this home's configured backlog (data directory $DATA)"
    }
  }
  show=$TASK_SHOW_OUTPUT
  state=$(show_field "$show" state)
  hold_kind=$(show_field_value "$show" hold_kind)
  body=$(show_field "$show" body)
  if [ "$state" != "done" ] && captain_or_parked_hold "$hold_kind"; then
    return 0
  fi
  if body_has_resolution_record "$body"; then
    if [ "$state" != "done" ] \
      && [ -n "$(body_hold_set_timestamp "$(decode_shown_value "$body")")" ]; then
      fail "captain-held task $id carries a recorded answer from an earlier call, but its newer hold never completed; re-run the hold or answer it again"
    fi
    return 0
  fi
  fail "captain-held task $id is neither held for the captain, parked, nor closed with a recorded captain answer"
}

# --- migrated legacy-id resolution on the Beads backend ---------------------
#
# A home that moved its backlog from markdown to Beads no longer carries the
# legacy hold ids a scout report attested: the migration rehomed every held
# row under a prefixed fm- id and recorded its markdown identity in the row's
# notes as "migrated from data/backlog.md id <legacy id>", alone or followed by
# " on <date>" (fm-hold-migration wrote the dated form on 2026-09-04). When an
# attested legacy id resolves to no task, the beads backend accepts the row the
# migration produced, found by scanning the configured graph's notes for either
# form of that marker line, and only when no row carries the marker by
# prepending the configured prefix to the legacy id - a name-only guess, so it
# is accepted solely for a row still held for the captain and only when it is
# the single such row. A markdown home keeps its legacy rows verbatim, so its
# exact-id resolution is unchanged.

CAPTAIN_MIGRATION_SCAN_LOADED=0
CAPTAIN_MIGRATION_SCAN_JSON=
NL_SEP=$'\n'

# Section-aware extraction from a .tasks.toml: only the named keys inside the
# named section, comments stripped. Prints "<key> <value>" lines.
captain_toml_section_entries() {  # <toml-file> <section> <key-alternation>
  [ -f "$1" ] || return 0
  LC_ALL=C awk -v section="[$2]" -v keys="^($3)[[:space:]]*=" '
    function trim(v) { sub(/^[[:space:]]+/, "", v); sub(/[[:space:]]+$/, "", v); return v }
    BEGIN { insection = 0 }
    {
      line = $0
      sub(/[[:space:]]*#.*/, "", line)
      line = trim(line)
      if (line ~ /^\[[^]]+\]$/) { insection = (line == section); next }
      if (!insection) next
      if (line ~ keys) {
        key = line
        sub(/[[:space:]]*=.*/, "", key)
        sub(/^[^=]*=[[:space:]]*/, "", line)
        gsub(/^"|"$/, "", line); gsub(/^'\''|'\''$/, "", line)
        printf "%s %s\n", key, line
      }
    }
  ' "$1"
}

captain_beads_toml_entries() {  # <toml-file>
  captain_toml_section_entries "$1" beads 'prefix|path|binary'
}

captain_beads_setting() {  # <entries-output> <setting>
  printf '%s\n' "$1" | sed -n "s/^$2 //p" | head -1
}

# Read the configured beads graph's row listing for a migration-note scan.
# The listing is deliberately re-read per unresolvable key: the cache below
# lives and dies with the command-substitution subshell every resolve_entry
# call site runs in, so it cannot persist across keys - bounded by a scout
# report's handful of attested ids. Returns 0 when the listing loads, and 2
# with the reason on stderr when the graph cannot be read.
captain_migration_scan_load() {  # <resolved-data-dir>
  local data=$1 root entries bd_bin bd_path backend
  [ "$CAPTAIN_MIGRATION_SCAN_LOADED" = 1 ] && return 0
  root=$(fm_backlog_root "$data") || {
    printf 'fm-captain-hold: the configured data directory cannot be resolved for a migration scan: %s\n' "$FM_BACKLOG_TRANSITION_ERROR" >&2
    return 2
  }
  backend=$(fm_tasks_axi_backend "$root") || return 2
  if [ "$backend" != beads ]; then
    CAPTAIN_MIGRATION_SCAN_LOADED=1
    return 0
  fi
  entries=$(captain_beads_toml_entries "$root/.tasks.toml")
  bd_bin=$(captain_beads_setting "$entries" binary)
  bd_path=$(captain_beads_setting "$entries" path)
  bd_bin=${bd_bin:-bd}
  if [ -z "$bd_path" ]; then
    printf 'fm-captain-hold: the beads backend carries no graph path in %s, so a migrated hold cannot be found\n' "$root/.tasks.toml" >&2
    return 2
  fi
  # A relative [beads] path resolves against the backlog root, the same rule
  # every other .tasks.toml path consumer uses, never against the process CWD.
  case "$bd_path" in
    /*) ;;
    *) bd_path="$root/$bd_path" ;;
  esac
  command -v "$bd_bin" >/dev/null 2>&1 || {
    printf 'fm-captain-hold: the beads binary %s is not on PATH, so a migrated hold cannot be found\n' "$bd_bin" >&2
    return 2
  }
  command -v jq >/dev/null 2>&1 || {
    printf 'fm-captain-hold: jq is required to scan the beads graph for a migrated hold\n' >&2
    return 2
  }
  local bd_err
  bd_err=$(mktemp "${TMPDIR:-/tmp}/fm-captain-hold-bd.XXXXXX") || {
    printf 'fm-captain-hold: cannot stage the beads graph read diagnostics\n' >&2
    return 2
  }
  if ! CAPTAIN_MIGRATION_SCAN_JSON=$(BEADS_DIR="$bd_path" "$bd_bin" list --all --json 2>"$bd_err"); then
    printf 'fm-captain-hold: reading the beads graph at %s failed (%s), so a migrated hold cannot be found\n' \
      "$bd_path" "$(sanitize_field "$(head -c 200 "$bd_err" | tr '\n' ' ')")" >&2
    rm -f "$bd_err"
    return 2
  fi
  rm -f "$bd_err"
  CAPTAIN_MIGRATION_SCAN_LOADED=1
  return 0
}

# Resolve one attested legacy id to the migrated row that carries it on the
# beads backend. Prints "<row id> <how>" and returns 0 when exactly one
# migration matches, returns 1 when none does, and returns 2 with the reason on
# stderr when the scan itself cannot run or is ambiguous. The marker note is the
# authoritative evidence and is scanned first; the bare configured prefix is a
# guess, so it only runs when no marker line matches any identity and it accepts
# a row solely when that row is itself still held for the captain.
resolve_migrated_entry() {  # <origin-or-empty> <entry>
  local origin=$1 entry=$2 data root entries prefix derived show backend
  local candidate candidate_matches prefixed matches count prefixed_matches prefixed_count
  data=$(fm_backlog_data_absolute "$DATA") || {
    printf 'fm-captain-hold: the migrated hold of %s cannot be resolved: %s\n' \
      "$entry" "${FM_BACKLOG_TRANSITION_ERROR:-the configured data directory $DATA cannot be resolved}" >&2
    return 2
  }
  root=$(fm_backlog_root "$data") || {
    printf 'fm-captain-hold: the migrated hold of %s cannot be resolved: %s\n' \
      "$entry" "${FM_BACKLOG_TRANSITION_ERROR:-the configured data directory $DATA cannot be resolved}" >&2
    return 2
  }
  backend=$(fm_tasks_axi_backend "$root") || return 2
  [ "$backend" = beads ] || return 1
  # Every identity this entry could have been migrated under: the raw entry,
  # and - for a pre-collapse channel key - the derived legacy identity its
  # origin would have minted, because fm-hold-migration recorded the DERIVED
  # id in each migrated row's marker note.
  CAPTAIN_MIGRATION_IDENTITIES=$entry
  if [ -n "$origin" ] && [ "$origin" != "$BINDING_ANY" ]; then
    derived=$(legacy_hold_id "$origin" "$entry")
    if [ "$derived" != "$entry" ]; then
      CAPTAIN_MIGRATION_IDENTITIES="$CAPTAIN_MIGRATION_IDENTITIES $derived"
    fi
  fi
  captain_migration_scan_load "$data" || return 2
  matches=
  if [ -n "$CAPTAIN_MIGRATION_SCAN_JSON" ]; then
    for candidate in $CAPTAIN_MIGRATION_IDENTITIES; do
      candidate_matches=$(printf '%s\n' "$CAPTAIN_MIGRATION_SCAN_JSON" | jq -r \
        --arg exact "migrated from data/backlog.md id $candidate" \
        --arg dated "migrated from data/backlog.md id $candidate on " \
        '.[] | select(((.notes // "") | split("\n")) | any(. == $exact or startswith($dated))) | .id' 2>/dev/null) || {
        printf 'fm-captain-hold: the beads graph scan for the migrated hold of %s could not be parsed\n' "$candidate" >&2
        return 2
      }
      matches="${matches}${matches:+$NL_SEP}${candidate_matches}"
    done
    count=$(printf '%s\n' "$matches" | sed '/^$/d' | wc -l | tr -d ' ')
    case "$count" in
      0) : ;;
      1) printf '%s migrated-note' "$(printf '%s\n' "$matches" | sed '/^$/d' | sed -n 1p)"; return 0 ;;
      *)
        printf 'fm-captain-hold: the migrated hold of %s is ambiguous: %s rows carry its marker line (identities tried: %s)\n' \
          "$entry" "$count" "$(printf '%s' "$CAPTAIN_MIGRATION_IDENTITIES" | tr ' ' ',')" >&2
        return 2
        ;;
    esac
  fi
  # No marker line anywhere: a mechanical migration keeps the legacy id under
  # the configured prefix, but that name alone is evidence of nothing, so only
  # a row still held for the captain - and only one of them - is accepted.
  entries=$(captain_beads_toml_entries "$root/.tasks.toml")
  prefix=$(captain_beads_setting "$entries" prefix)
  [ -n "$prefix" ] || return 1
  prefixed_matches=
  for candidate in $CAPTAIN_MIGRATION_IDENTITIES; do
    case "$prefix" in
      *-) prefixed="$prefix$candidate" ;;
      *) prefixed="$prefix-$candidate" ;;
    esac
    # Same shell rule as task_show_or_fail: the row is read out of
    # TASK_SHOW_OUTPUT, so the read cannot sit inside a command substitution.
    task_show "$prefixed" 2>/dev/null || {
      [ "$?" -ne 124 ] || return 124
      continue
    }
    show=$TASK_SHOW_OUTPUT
    [ "$(show_field_value "$show" hold_kind)" = captain ] || continue
    prefixed_matches="${prefixed_matches}${prefixed_matches:+$NL_SEP}$prefixed"
  done
  prefixed_count=$(printf '%s\n' "$prefixed_matches" | sed '/^$/d' | wc -l | tr -d ' ')
  case "$prefixed_count" in
    0) return 1 ;;
    1) printf '%s migrated-prefix' "$prefixed_matches"; return 0 ;;
  esac
  printf 'fm-captain-hold: the migrated hold of %s is ambiguous: %s captain-held rows carry the configured prefix (identities tried: %s)\n' \
    "$entry" "$prefixed_count" "$(printf '%s' "$CAPTAIN_MIGRATION_IDENTITIES" | tr ' ' ',')" >&2
  return 2
}

# Resolve one inventory entry or channel key to the task that carries it: the
# exact task id when it exists, else the legacy derived identity, else - on the
# beads backend - the migrated row the markdown-to-beads hold migration wrote.
# Prints "<resolved id> <how>", where <how> is exact, legacy, migrated-note or
# migrated-prefix, so a caller can record which evidence carried the attestation.
resolve_entry() {  # <origin-or-empty> <entry>; prints "<id> <how>" or fails
  local origin=$1 entry=$2 legacy migrated rc
  if task_show "$entry"; then
    printf '%s exact' "$entry"
    return 0
  fi
  if [ -n "$origin" ] && [ "$origin" != "$BINDING_ANY" ]; then
    legacy=$(legacy_hold_id "$origin" "$entry")
    if task_show "$legacy"; then
      printf '%s legacy' "$legacy"
      return 0
    fi
  fi
  rc=0
  migrated=$(resolve_migrated_entry "$origin" "$entry") || rc=$?
  case "$rc" in
    0) printf '%s' "$migrated"; return 0 ;;
    2) return 2 ;;
    124) return 124 ;;
  esac
  if [ -n "$origin" ] && [ "$origin" != "$BINDING_ANY" ]; then
    legacy=$(legacy_hold_id "$origin" "$entry")
    fail "no captain-held task $entry and no migrated hold for it in this home's configured backlog (data directory $DATA); the nearest legacy identity $legacy also resolves to nothing"
  fi
  fail "no captain-held task $entry and no migrated hold for it in this home's configured backlog (data directory $DATA)"
}

body_hold_set_timestamp() {  # <decoded-task-body>
  printf '%s\n' "$1" \
    | sed -n \
      -e '1s/^Captain hold set: \([0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z\)$/\1/p' \
      -e '1s/^Captain hold set: \([0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\)$/\1/p' \
    | head -1
}

# The head of a held call's body: its hold-set stamp, then its origin line,
# then its key line, each read from wherever the body carries it, then the rest
# of the body after a blank line. bin/fm-fleet-snapshot.sh reads the origin
# only from the line under the stamp, so every write of the stamp, the origin or
# the key goes through here.
compose_hold_body() {  # <stamp-line> <body-below-stamp>
  local head=$1 origin key rest
  origin=$(printf '%s\n' "$2" | sed -n '/^Captain hold origin: /{p;q;}')
  key=$(printf '%s\n' "$2" | sed -n '/^Captain hold key: /{p;q;}')
  rest=$(printf '%s\n' "$2" \
    | awk '/^Captain hold (origin|key): / { dropped = 1; next }
           $0 == "" && dropped && blank { next }
           { dropped = 0; print; blank = ($0 == "") }' \
    | awk 'NF || started { started = 1; print }')
  [ -z "$origin" ] || head=$(printf '%s\n%s' "$head" "$origin")
  [ -z "$key" ] || head=$(printf '%s\n%s' "$head" "$key")
  if [ -n "$rest" ]; then
    printf '%s\n\n%s' "$head" "$rest"
  else
    printf '%s' "$head"
  fi
}

write_hold_set_stamp() {  # <task-id> <shown-body> <timestamp> <preserve-existing-0-or-1>
  local id=$1 body=$2 hold_set=$3 preserve=$4 existing new_body tmp
  body=$(decode_shown_value "$body") \
    || fail "could not decode the existing body for $id"
  existing=$(body_hold_set_timestamp "$body")
  if [ "$preserve" = 1 ] && [ -n "$existing" ]; then
    return 0
  fi
  if [ -n "$existing" ]; then
    body=${body#"Captain hold set: $existing"}
    case "$body" in
      $'\n\n'*) body=${body#$'\n\n'} ;;
      $'\n'*) body=${body#$'\n'} ;;
    esac
  fi
  new_body=$(compose_hold_body "Captain hold set: $hold_set" "$body")
  tmp=$(umask 077; mktemp "${TMPDIR:-/tmp}/fm-captain-hold-stamp.XXXXXX") \
    || fail "cannot stage the hold-set stamp"
  if ! printf '%s\n' "$new_body" > "$tmp"; then
    rm -f -- "$tmp"
    fail "cannot stage the hold-set stamp for $id"
  fi
  if ! tasks_axi update "$id" --body-file "$tmp" >/dev/null; then
    rm -f -- "$tmp"
    fail "could not record the hold-set stamp on $id"
  fi
  rm -f -- "$tmp"
}

# The origin a hold was recorded for lives in the held task's own body, on a
# line of its own, so `complete` can tell a call held for this origin from one
# held for another. Omitting --origin leaves any existing association intact.
body_hold_origin() {  # <decoded-task-body>
  printf '%s\n' "$1" | sed -n 's/^Captain hold origin: \(.*\)$/\1/p' | head -1
}

task_identity() {
  local id=$1
  if task_show "$id"; then
    id=$(show_field_value "$TASK_SHOW_OUTPUT" id)
    validate_slug backend-task-id "$id"
  elif ! printf '%s\n' "$TASK_SHOW_OUTPUT" | grep -q '^code: NOT_FOUND$'; then
    fail "could not resolve the backend identity of $id"
  fi
  printf '%s' "$id"
}

# A `Captain hold <what>: <value>` body line just below the hold-set stamp,
# replacing any earlier line of that kind; an empty value only removes it.
write_hold_line() {  # <task-id> <shown-body> <what> <value-or-empty>
  local id=$1 body=$2 what=$3 value=$4 stamp rest new_body tmp
  body=$(decode_shown_value "$body") \
    || fail "could not decode the existing body for $id"
  stamp=$(printf '%s\n' "$body" | sed -n 1p)
  [ -n "$(body_hold_set_timestamp "$body")" ] \
    || fail "task $id lost its hold-set stamp before its $what was recorded"
  rest=$(printf '%s\n' "$body" | sed 1d | awk -v line="Captain hold $what: " 'index($0, line) != 1')
  [ -z "$value" ] || rest=$(printf 'Captain hold %s: %s\n%s' "$what" "$value" "$rest")
  new_body=$(compose_hold_body "$stamp" "$rest")
  tmp=$(umask 077; mktemp "${TMPDIR:-/tmp}/fm-captain-hold-line.XXXXXX") \
    || fail "cannot stage the hold $what"
  if ! printf '%s\n' "$new_body" > "$tmp"; then
    rm -f -- "$tmp"
    fail "cannot stage the hold $what for $id"
  fi
  if ! tasks_axi update "$id" --body-file "$tmp" >/dev/null; then
    rm -f -- "$tmp"
    printf 'fm-captain-hold: could not record the hold %s on %s\n' "$what" "$id" >&2
    return 1
  fi
  rm -f -- "$tmp"
}

# The key a hold follows lives on its own `Captain hold key: <key> on <task>`
# body line, where <task> names the status log that carries the key (the
# hold's --origin when it named one, else the held task itself). The line
# exists only while its call is open: every resolution path strips it when the
# call ends (normalize_resolved_body), so a key line on an open captain hold
# always belongs to the current call.
body_hold_key() {  # <decoded-task-body>; prints "<key> <status-task>"
  printf '%s\n' "$1" \
    | sed -n 's/^Captain hold key: \([A-Za-z0-9._-][A-Za-z0-9._-]*\) on \([A-Za-z0-9._-][A-Za-z0-9._-]*\)$/\1 \2/p' \
    | head -1
}

key_open_in_log() {  # <status-task> <key>
  _fm_open_set_has "$(status_open_decisions "$STATE/$1.status")" "$2"
}

# Replace whatever key line the body carries with the one for <key>, in the
# head compose_hold_body writes; an empty <key> only removes it. A
# <new-hold-set> timestamp replaces the stamp in the same write.
write_hold_key() {  # <task-id> <shown-body> <key-or-empty> <status-task> [new-hold-set]
  local id=$1 body=$2 key=$3 log=$4 stamp rest new_body tmp
  body=$(decode_shown_value "$body") \
    || fail "could not decode the existing body for $id"
  stamp=$(printf '%s\n' "$body" | sed -n 1p)
  [ -n "$(body_hold_set_timestamp "$body")" ] \
    || fail "task $id lost its hold-set stamp before its key was recorded"
  [ -z "${5:-}" ] || stamp="Captain hold set: $5"
  rest=$(printf '%s\n' "$body" | sed 1d | awk '!/^Captain hold key: /')
  [ -z "$key" ] || rest=$(printf 'Captain hold key: %s on %s\n%s' "$key" "$log" "$rest")
  new_body=$(compose_hold_body "$stamp" "$rest")
  [ "$new_body" != "$body" ] || return 0
  tmp=$(umask 077; mktemp "${TMPDIR:-/tmp}/fm-captain-hold-key.XXXXXX") \
    || fail "cannot stage the hold key"
  if ! printf '%s\n' "$new_body" > "$tmp"; then
    rm -f -- "$tmp"
    fail "cannot stage the hold key for $id"
  fi
  if ! tasks_axi update "$id" --body-file "$tmp" >/dev/null; then
    rm -f -- "$tmp"
    printf 'fm-captain-hold: could not record the hold key on %s\n' "$id" >&2
    return 1
  fi
  rm -f -- "$tmp"
}

# Best-effort restoration removes a refused hold attempt's stamp while
# preserving the prior body; the new origin has not been published yet.
# tasks-axi cannot write an empty body, and a task that began empty carries no
# earlier answer for a stale stamp to mislabel, so that case keeps its body.
restore_hold_body() {  # <task-id> <shown-original-body>
  local id=$1 body tmp
  body=$(decode_shown_value "$2") || return 1
  [ -n "$body" ] || return 0
  tmp=$(umask 077; mktemp "${TMPDIR:-/tmp}/fm-captain-hold-restore.XXXXXX") || return 1
  if ! printf '%s\n' "$body" > "$tmp" || ! tasks_axi update "$id" --body-file "$tmp" >/dev/null; then
    rm -f -- "$tmp"
    printf 'fm-captain-hold: could not restore the body of %s after an incomplete hold\n' "$id" >&2
    return 1
  fi
  rm -f -- "$tmp"
}

refuse_self_inventory() {
  local origin=$1 entry=$2 meta="$STATE/$1.meta"
  if list_has_key "$(meta_value "$meta" decision_keys)" "$entry"; then
    fail "origin $origin cannot be its own captain-call inventory entry; historical decision_keys in $meta still contains $entry; hold a separate captain task with --origin $origin, replace only $entry in the final decision_keys= line with that task id while preserving all other entries, then re-run complete $origin <task-id>"
  fi
  fail "origin $origin cannot be its own captain-call inventory entry; hold a separate captain task for the call and list that task"
}

# --- Done-archive reads on the markdown backend -----------------------------
#
# Done retention moves closed markdown rows into the configured archive, which
# tasks-axi show never reads, so an answered call a scout attested would read as
# absent once retention ran. Only the completion gate consults the archive: an
# archived row is closed, so it can satisfy the gate solely through a recorded
# resolution, and every mutating path keeps seeing it as absent.

# The [markdown] archive key tasks-axi would honour, resolved with tasks-axi's
# own source precedence: the backlog root's .tasks.toml first, then the
# user-level $HOME/.tasks-axi/config.toml. Empty when neither sets it; a relative
# value resolves against the backlog root wherever it was configured, the way
# tasks-axi resolves it.
captain_markdown_archive_setting() {  # <backlog-root>
  local root=$1 archive
  archive=$(captain_toml_section_entries "$root/.tasks.toml" markdown archive | sed -n 's/^archive //p' | head -1)
  if [ -z "$archive" ] && [ -n "${HOME:-}" ]; then
    archive=$(captain_toml_section_entries "$HOME/.tasks-axi/config.toml" markdown archive | sed -n 's/^archive //p' | head -1)
  fi
  printf '%s\n' "$archive"
}

# The archive tasks-axi writes: the [markdown] archive key resolved against the
# backlog root, else done-archive.md beside the addressed backlog file. Returns
# 1 when the configured backend keeps no markdown archive.
captain_markdown_archive_path() {
  local data root backend archive file
  data=$(fm_backlog_data_absolute "$DATA") || return 1
  root=$(fm_backlog_root "$data") || return 1
  backend=$(fm_tasks_axi_backend "$root" 2>/dev/null) || return 1
  [ "$backend" = markdown ] || return 1
  archive=$(captain_markdown_archive_setting "$root")
  case "$archive" in
    '')
      file=$(fm_backlog_file "$data") || return 1
      archive="${file%/*}/done-archive.md"
      ;;
    /*) ;;
    *) archive="$root/$archive" ;;
  esac
  printf '%s\n' "$archive"
}

# The answered-call check and search (bin/fm-answered-calls-lib.sh owns the
# reading and the score). ANSWERED_CALL_LINE is the score at which `hold`
# refuses: the 6 Dec 2026 replay of a month of real calls (306) fired at it on
# 3, one true repeat and two near-twins asked minutes apart, and every repeat
# wording the trial sessions wrote scored over it.
ANSWERED_CALL_LINE=0.60
ANSWERED_MATCHED_IDS=

home_label() {  # <path>
  case "$1" in
    "$FM_HOME"/*) printf '%s' "${1#"$FM_HOME"/}" ;;
    *) printf '%s' "$1" ;;
  esac
}

# Sets ANSWERED_SOURCES to the backlog file and its Done archive with their
# labels, as fm_answered_calls takes them. Returns 1 on a backend that keeps
# no markdown backlog, which this search cannot read.
ANSWERED_SOURCES=()
answered_call_sources() {
  local data root backend file archive
  data=$(fm_backlog_data_absolute "$DATA") || return 1
  root=$(fm_backlog_root "$data") || return 1
  backend=$(fm_tasks_axi_backend "$root" 2>/dev/null) || return 1
  [ "$backend" = markdown ] || return 1
  file=$(fm_backlog_file "$data") || return 1
  ANSWERED_SOURCES=("$file" "$(home_label "$file")")
  archive=$(captain_markdown_archive_path) || archive=
  if [ -n "$archive" ] && [ -f "$archive" ]; then
    ANSWERED_SOURCES+=("$archive" "$(home_label "$archive")")
  fi
}

# Refuse a new call that matches one the captain already answered, unless
# --new-question says how it differs; then ANSWERED_MATCHED_IDS names what it
# matched. The task's own id is skipped only while its row is live: a new row
# under an archived answered call's id is that call asked again.
answered_call_guard() {  # <task-id> <live-0-or-1> <title> <reason> <origin> <new-question>
  local id=$1 live=$2 title=$3 reason=$4 origin=$5 differs=$6 matches exclude=''
  ANSWERED_MATCHED_IDS=
  if ! answered_call_sources; then
    printf 'fm-captain-hold: the check against answered calls reads a markdown backlog only; %s was held unchecked\n' "$id" >&2
    return 0
  fi
  [ "$live" = 0 ] || exclude=$id
  if ! matches=$(FM_ANSWERED_QUERY="$id $title $reason $origin" FM_ANSWERED_EXCLUDE="$exclude" FM_ANSWERED_REASON="$reason" \
    FM_ANSWERED_LINE="$ANSWERED_CALL_LINE" FM_ANSWERED_LIMIT=3 FM_ANSWERED_WORDS=400 \
    fm_answered_calls match "${ANSWERED_SOURCES[@]}"); then
    printf 'fm-captain-hold: the answered calls could not be read; %s was held unchecked\n' "$id" >&2
    return 0
  fi
  [ -n "$matches" ] || return 0
  if [ -n "$differs" ]; then
    ANSWERED_MATCHED_IDS=$(printf '%s\n' "$matches" | sed -n 's/^  \([^ ]*\) (answered .*/\1/p' | paste -sd ' ' -)
    return 0
  fi
  {
    printf 'fm-captain-hold: refused: %s looks like a question the captain has already answered. Nothing was written.\n' "$id"
    printf '%s\n' "$matches"
    printf 'Tell him what he said instead of asking again. His whole record: %s answered --id <id>\n' "$0"
    printf 'If this really is a different question, repeat the command with --new-question '"'"'<how it differs>'"'"'; that reason is recorded on %s.\n' "$id"
  } >&2
  exit 3
}

command_answered() {
  local mode=search id='' hours=24 max_chars=1000000 words
  if ! answered_call_sources; then
    printf 'fm-captain-hold: answered reads a markdown backlog only\n' >&2
    exit 1
  fi
  case "${1:-}" in
    --id)
      [ "$#" -eq 2 ] || { usage >&2; exit 2; }
      validate_slug task-id "$2"
      mode=id id=$2 ;;
    --recent)
      shift
      mode=recent
      if [ "$#" -gt 0 ] && [ "${1#--}" = "$1" ]; then hours=$1; shift; fi
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --max-chars) shift; max_chars=${1:-} ;;
          *) usage >&2; exit 2 ;;
        esac
        shift
      done
      case "$hours$max_chars" in ''|*[!0-9]*) fail "--recent hours and --max-chars must be whole numbers" ;; esac
      ;;
    ''|-*) usage >&2; exit 2 ;;
  esac
  case "$mode" in
    id)
      words=$(FM_ANSWERED_ID="$id" fm_answered_calls id "${ANSWERED_SOURCES[@]}") || exit 1
      [ -n "$words" ] || fail "no answered call has id $id"
      printf '%s\n' "$words"
      ;;
    recent)
      # TRIAL to 13 Dec 2026: the startup summary's list of his recent answers
      # (bin/fm-session-start.sh); remove or keep it after that date.
      FM_ANSWERED_NOW=$(date -u +%s) FM_ANSWERED_HOURS="$hours" FM_ANSWERED_MAX_CHARS="$max_chars" \
        FM_ANSWERED_HEADER="ANSWERED BY THE CAPTAIN in the last ${hours}h, newest first: never put one to him again; a report or line that still calls one open is out of date (whole record: bin/fm-captain-hold.sh answered --id <id>)" \
        fm_answered_calls recent "${ANSWERED_SOURCES[@]}" || exit 1
      ;;
    search)
      FM_ANSWERED_QUERY="$*" FM_ANSWERED_LINE=0 FM_ANSWERED_LIMIT=5 FM_ANSWERED_WORDS=0 \
        fm_answered_calls match "${ANSWERED_SOURCES[@]}" || exit 1
      ;;
  esac
}

# Read an archived row into TASK_SHOW_OUTPUT exactly as tasks-axi shows a live
# one, by replaying its newest archived block under a scratch Done section. A
# reused id can be archived more than once, and retention appends, so the last
# block is the newest. Returns 1 when the row is not archived.
task_show_archived() {  # <id>; sets TASK_SHOW_OUTPUT
  local id=$1 archive dir status=0 secs=${FM_BACKLOG_ROW_TIMEOUT_SECS:-10}
  TASK_SHOW_OUTPUT=
  case "$secs" in ''|*[!0-9]*) secs=10 ;; esac
  [ "$secs" -gt 0 ] 2>/dev/null || secs=10
  archive=$(captain_markdown_archive_path) || return 1
  [ -f "$archive" ] || return 1
  dir=$(umask 077; mktemp -d "${TMPDIR:-/tmp}/fm-captain-hold-archive.XXXXXX") \
    || fail "cannot stage the Done archive read for $id"
  printf 'backend = "markdown"\n' > "$dir/.tasks.toml"
  {
    printf '## Done\n'
    LC_ALL=C awk -v id="$id" '
      /^- \[.\] / {
        rest = substr($0, 7)
        inrow = (rest == id || index(rest, id " ") == 1)
        if (inrow) block = $0 "\n"
        next
      }
      inrow && ($0 == "" || $0 ~ /^[[:space:]]/) { block = block $0 "\n"; next }
      { inrow = 0 }
      END { printf "%s", block }
    ' "$archive"
  } > "$dir/backlog.md" || status=1
  if [ "$status" -eq 0 ]; then
    # The replayed archive read gets the same bound as a live backlog read, so a
    # wedged tasks-axi cannot hang verify, or complete while it holds the origin
    # metadata lock. A bound hit is not absence, so it stops loudly with 124.
    # shellcheck disable=SC2016  # Expansion is deliberately deferred to the child shell.
    TASK_SHOW_OUTPUT=$(fm_run_timed "$secs" bash -c \
      'cd "$1" 2>/dev/null || exit 1; shift; exec tasks-axi show "$@"' \
      _ "$dir" "$id" --full --file "$dir/backlog.md" 2>/dev/null)
    status=$?
    if [ "$status" -eq 124 ]; then
      printf 'fm-captain-hold: tasks-axi show %s exceeded its %ss Done-archive read bound\n' "$id" "$secs" >&2
    elif [ "$status" -ne 0 ]; then
      status=1
    fi
  fi
  rm -f -- "$dir/backlog.md" "$dir/.tasks.toml"
  rmdir -- "$dir" 2>/dev/null || true
  return "$status"
}

# The archived row an entry names, under its exact id or its legacy identity.
# A read that hit its bound is not absence: it returns 124 so the caller stops
# loudly instead of reading the row as unarchived.
archived_entry() {  # <origin-or-empty> <entry>; prints the archived id
  local origin=$1 entry=$2 legacy status=0
  task_show_archived "$entry" || status=$?
  if [ "$status" -eq 0 ]; then
    printf '%s' "$entry"
    return 0
  fi
  [ "$status" -ne 124 ] || return 124
  if [ -n "$origin" ] && [ "$origin" != "$BINDING_ANY" ]; then
    legacy=$(legacy_hold_id "$origin" "$entry")
    status=0
    task_show_archived "$legacy" || status=$?
    if [ "$status" -eq 0 ]; then
      printf '%s' "$legacy"
      return 0
    fi
    [ "$status" -ne 124 ] || return 124
  fi
  return 1
}

# Resolve one entry and verify the row it names is durably captain-held. A
# resolution failure that is not the read bound keeps resolve_entry's own
# status - its stderr already named the entry; 124 means the backend never
# answered, which is not the same as an unknown entry and must not be spent
# as absence. The result carries the attestation evidence and whether an
# origin was recorded, so completion can disclose the legacy fallback.
# <attested> is 1 for an entry this origin's own recorded inventory already
# carries and the caller does not list again: a completion that recorded it
# checked then that the call was held for this origin. When such a call has
# since been re-held for another origin and is now answered or closed there,
# it has moved away and is settled, so it no longer blocks this origin
# (origin-state "moved:<its origin>"); while it is still open there, it refuses
# naming that origin. A listed entry always needs this origin's own record.
verify_entry_durable() {  # <origin-or-empty> <entry> [<attested 0|1>]; prints "<id> <how> <origin-state>"
  local origin=$1 entry=$2 attested=${3:-0} resolved resolve_status=0 id how stored origin_state=unrecorded origin_id stored_id resolve_err archived archived_status
  local settled=0
  # The origin task is never its own captain-call inventory: it is the work the
  # calls were found in, so accepting it would let a refused hold look recorded.
  if [ -n "$origin" ] && [ "$origin" != "$BINDING_ANY" ] && [ "$entry" = "$origin" ]; then
    refuse_self_inventory "$origin" "$entry"
  fi
  resolve_err=$(mktemp "${TMPDIR:-/tmp}/fm-captain-hold-resolve.XXXXXX") \
    || fail "cannot stage the resolution diagnostics for $entry"
  resolved=$(resolve_entry "$origin" "$entry" 2>"$resolve_err") || resolve_status=$?
  if [ "$resolve_status" -eq 1 ]; then
    archived_status=0
    archived=$(archived_entry "$origin" "$entry") || archived_status=$?
    if [ "$archived_status" -eq 0 ]; then
      resolved="$archived archived"
      resolve_status=0
    elif [ "$archived_status" -eq 124 ]; then
      rm -f -- "$resolve_err"
      exit 124
    else
      cat "$resolve_err" >&2
    fi
  else
    cat "$resolve_err" >&2
  fi
  rm -f -- "$resolve_err"
  if [ "$resolve_status" -ne 0 ]; then
    [ "$resolve_status" -ne 124 ] \
      || fail "the backlog backend exceeded its read bound resolving $entry"
    exit "$resolve_status"
  fi
  id=${resolved%% *}
  how=${resolved##* }
  verify_hold_durable "$id"
  id=$(show_field_value "$TASK_SHOW_OUTPUT" id)
  validate_slug backend-task-id "$id"
  # verify_hold_durable proved the row durable, so one that is Done or no
  # longer held or parked for the captain carries his recorded answer.
  if [ "$(show_field "$TASK_SHOW_OUTPUT" state)" = "done" ] \
    || ! captain_or_parked_hold "$(show_field_value "$TASK_SHOW_OUTPUT" hold_kind)"; then
    settled=1
  fi
  stored=$(body_hold_origin "$(decode_shown_value "$(show_field "$TASK_SHOW_OUTPUT" body)")")
  origin_id=$origin
  if [ -n "$origin" ] && [ "$origin" != "$BINDING_ANY" ]; then
    origin_id=$(task_identity "$origin") || exit $?
    [ "$id" != "$origin_id" ] || refuse_self_inventory "$origin" "$entry"
  fi
  if [ -n "$stored" ]; then
    if [ -n "$origin" ] && [ "$origin" != "$BINDING_ANY" ]; then
      stored_id=$(task_identity "$stored") || exit $?
      if [ "$stored_id" != "$origin_id" ]; then
        if [ "$attested" = 1 ]; then
          [ "$settled" = 0 ] \
            || { printf '%s %s moved:%s\n' "$id" "$how" "$stored"; return 0; }
          fail "captain-held task $id in the reviewed inventory of $origin has moved to origin $stored and is still open there; it stops blocking $origin once answered or closed under $stored"
        fi
        fail "captain-held task $id was held for origin $stored, not $origin; hold a task for $origin or list the right one"
      fi
    fi
    origin_state=recorded
  fi
  printf '%s %s %s\n' "$id" "$how" "$origin_state"
}

command_hold() {
  local id=${1:-} title='' reason='' repo='' origin='' until='' show state existing_title='' body='' hold_kind hold_set occurrence
  local existing_hold_kind='' existing_held='' preserve_hold_set=0 stored_reason original_body='' hold_status=0
  local key='' key_log='' link policy="$DATA/$id/hold-pr-policy.json" keep_policy=0 tmp
  local new_question='' live=0 checked=0 today
  [ "$#" -ge 1 ] || { usage >&2; exit 2; }
  shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --title) shift; title=${1:-} ;;
      --reason) shift; reason=${1:-} ;;
      --repo) shift; repo=${1:-} ;;
      --origin) shift; origin=${1:-} ;;
      --until) shift; until=${1:-} ;;
      --key) shift; key=${1:-} ;;
      --new-question) shift; new_question=${1:-}; validate_one_line new-question "$new_question" ;;
      *) usage >&2; exit 2 ;;
    esac
    shift
  done
  validate_slug task-id "$id"
  [ -n "$reason" ] || fail "reason must not be empty"
  if [ -n "$key" ]; then
    validate_slug key "$key"
    [ "${#key}" -le 128 ] || fail "key must be at most 128 characters: $key"
  fi
  # bin/fm-hold-reason-lib.sh owns the storage constraint and reversible encoding.
  stored_reason=$(fm_hold_reason_encode "$reason") || fail "could not encode the hold reason"
  if [ -n "$origin" ]; then
    validate_slug origin-id "$origin"
  fi
  if [ -n "$until" ]; then
    case "$until" in
      [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) : ;;
      *) fail "--until must be a YYYY-MM-DD date: $until" ;;
    esac
  fi
  hold_set=${FM_CAPTAIN_HOLD_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}
  case "$hold_set" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z) : ;;
    *) fail "FM_CAPTAIN_HOLD_NOW must be a UTC YYYY-MM-DDTHH:MM:SSZ timestamp" ;;
  esac
  if [ -n "$until" ]; then
    today=$(perl -MTime::Local=timegm -e 'my @u = $ARGV[0] =~ /(\d+)/g; my @t = localtime(timegm($u[5], $u[4], $u[3], $u[2], $u[1] - 1, $u[0])); printf("%04d-%02d-%02d", $t[5] + 1900, $t[4] + 1, $t[3])' "$hold_set") \
      || fail "could not read today's date"
    [[ "$until" > "$today" ]] \
      || fail "--until $until is not after today ($today): a call put off to a date that has come is due now; hold it without --until"
  fi
  acquire_task_control_lock "$id"
  require_tasks_axi
  if task_show "$id"; then
    show=$TASK_SHOW_OUTPUT
    state=$(show_field "$show" state)
    [ "$state" != "done" ] \
      || fail "task $id is already closed; a new captain call needs its own task"
    [ "$(show_field_value "$show" kind)" != idea ] \
      || fail "task $id is an idea, which never waits on the captain; change its kind first (bin/fm-tasks-axi.sh update $id --kind ship)"
    existing_hold_kind=$(show_field_value "$show" hold_kind)
    existing_held=$(show_field_value "$show" held)
    if [ "$existing_hold_kind" = captain ] && [ "$existing_held" = yes ]; then
      preserve_hold_set=1
    fi
    existing_title=$(show_field_value "$show" title)
    [ -z "$title" ] || [ "$existing_title" = "$title" ] || fail "existing task $id has a different title"
    live=1
  else
    [ -n "$title" ] || fail "--title is required to create task $id"
    validate_one_line title "$title"
  fi
  # A call he already answered is refused before anything is written; the
  # same call held again (a deferral, an unpark) is not a new question.
  if ! captain_or_parked_hold "$existing_hold_kind" \
    || [ "$(show_field_value "$show" hold_reason)" != "$stored_reason" ]; then
    answered_call_guard "$id" "$live" "${title:-$existing_title}" "$reason" "$origin" "$new_question"
    checked=1
  fi
  if [ "$live" = 0 ]; then
    if [ -z "$repo" ] && [ -n "$origin" ] && [ -f "$STATE/$origin.meta" ]; then
      repo=$(meta_value "$STATE/$origin.meta" project)
      repo=${repo%/}
      repo=${repo##*/}
    fi
    [ -n "$repo" ] || repo=firstmate
    validate_one_line repo "$repo"
    [ -z "$origin" ] || body=$(printf 'Origin: %s' "$origin")
    # tasks-axi add never passes --due. Beads due.required would refuse this
    # create, and captain holds have no due semantics, so waive it for this
    # call only. --kind captain stays metadata; Beads native type is task.
    if [ -n "$body" ]; then
      BD_DUE_REQUIRED=false tasks_axi add "$id" "$title" --kind captain --repo "$repo" --body "$body" >/dev/null \
        || fail "could not create task $id"
    else
      BD_DUE_REQUIRED=false tasks_axi add "$id" "$title" --kind captain --repo "$repo" >/dev/null \
        || fail "could not create task $id"
    fi
  fi
  # A repeated hold may ask a different question even if it keeps its timestamp.
  # A parked call given back with its own reason (bin/fm-parked-pile.sh unpark)
  # is the same call, so a PR policy that still matches it is kept.
  if [ "$existing_hold_kind" = parked ] && [ "$(show_field_value "$show" hold_reason)" = "$stored_reason" ] \
    && [ -f "$policy" ] && [ ! -L "$policy" ] && [ ! -L "$DATA/$id" ] \
    && [ "$(jq -r .fingerprint "$policy" 2>/dev/null)" = "$(pr_hold_fingerprint "$show")" ]; then
    keep_policy=1
  else
    rm -f -- "$policy"
  fi
  # Publish the timestamp before the captain-hold annotation. A concurrent
  # snapshot may see the harmless stamp by itself, but can never see a newly
  # held task without the timestamp that defines this hold lifecycle's age.
  # Resolve the origin identity before stamping or holding. A lookup failure
  # leaves an existing task untouched, but a missing row was already created.
  if [ -n "$origin" ]; then
    origin=$(task_identity "$origin") || exit $?
  fi
  task_show_or_fail "$id" "task $id disappeared before recording its hold-set stamp"
  original_body=$(show_field "$show" body)
  # The key this hold follows (see "a hold follows its key" below): named
  # here, or kept from an active or parked hold of the same call - the same
  # reason - while it stays open. A new reason is a new call that never
  # inherits a key.
  if [ -n "$key" ]; then
    key_log=${origin:-$id}
    key_open_in_log "$key_log" "$key" \
      || fail "key $key is not an open keyed decision or blocker in $key_log's status log; a hold follows only an open key"
  elif captain_or_parked_hold "$existing_hold_kind"; then
    link=$(body_hold_key "$(decode_shown_value "$original_body")")
    if [ -n "$link" ]; then
      key=${link%% *}
      key_log=${link#* }
      if [ "$(show_field_value "$show" hold_reason)" != "$stored_reason" ]; then
        printf 'fm-captain-hold: the hold on %s no longer follows key %s: its reason changed, so it is a new call; name --key %s again to keep following it\n' \
          "$id" "$key" "$key" >&2
        key=''
      elif ! key_open_in_log "$key_log" "$key"; then
        printf 'fm-captain-hold: the hold on %s no longer follows key %s: it is not open in %s'"'"'s status log\n' \
          "$id" "$key" "$key_log" >&2
        key=''
      fi
    fi
  fi
  write_hold_set_stamp "$id" "$(show_field "$show" body)" "$hold_set" "$preserve_hold_set"
  task_show_or_fail "$id" "task $id disappeared while recording its hold-set stamp"
  [ -n "$(body_hold_set_timestamp "$(show_field_value "$show" body)")" ] \
    || fail "task $id did not retain its hold-set stamp"
  # Like the stamp, the key is recorded before the hold becomes visible, so a
  # follower can never see this call held without the key it follows.
  if ! write_hold_key "$id" "$(show_field "$show" body)" "$key" "$key_log"; then
    restore_hold_body "$id" "$original_body" || true
    fail "could not record the key task $id follows"
  fi
  if [ -n "$until" ]; then
    tasks_axi hold "$id" --reason "$stored_reason" --kind captain --until "$until" >/dev/null \
      || hold_status=$?
  else
    tasks_axi hold "$id" --reason "$stored_reason" --kind captain >/dev/null \
      || hold_status=$?
  fi
  if [ "$hold_status" -ne 0 ]; then
    # Restore the body without resolving its old origin again. The new origin
    # is still unpublished even if this best-effort restoration fails.
    restore_hold_body "$id" "$original_body" || true
    fail "could not hold task $id for the captain"
  fi
  task_show "$id" || fail "task $id disappeared while holding it"
  show=$TASK_SHOW_OUTPUT
  hold_kind=$(show_field_value "$show" hold_kind)
  [ "$hold_kind" = captain ] || fail "task $id did not retain its captain hold"
  [ -n "$(body_hold_set_timestamp "$(show_field_value "$show" body)")" ] \
    || fail "task $id lost its hold-set stamp while being held"
  if [ "$keep_policy" = 1 ]; then
    tmp=$(umask 077; mktemp "$DATA/$id/.hold-pr-policy.XXXXXX") || fail "could not keep the PR policy of $id"
    if ! jq --arg fingerprint "$(pr_hold_fingerprint "$show")" '.fingerprint = $fingerprint' "$policy" > "$tmp" \
      || ! mv -f -- "$tmp" "$policy"; then
      rm -f -- "$tmp"
      fail "could not keep the PR policy of $id"
    fi
  fi
  occurrence=$(( $(resolution_record_count "$(show_field "$show" body)") + 1 ))
  publish_parent_hold "$id" "$occurrence" needs-decision "$reason" "$until"
  if [ -n "$origin" ]; then
    write_hold_line "$id" "$(show_field "$show" body)" origin "$origin" || exit $?
  fi
  # A checked call records why it went ahead past an answered one, and drops
  # the reason an earlier call on this task gave.
  if [ "$checked" = 1 ]; then
    task_show_or_fail "$id" "task $id disappeared before recording how it differs"
    [ -z "$new_question" ] || [ -z "$ANSWERED_MATCHED_IDS" ] \
      || new_question="$new_question (it differs from $ANSWERED_MATCHED_IDS)"
    if [ -n "$new_question" ] \
      || case $'\n'"$(decode_shown_value "$(show_field "$show" body)")" in *$'\nCaptain hold new question: '*) true ;; *) false ;; esac; then
      write_hold_line "$id" "$(show_field "$show" body)" 'new question' "$new_question" || exit $?
    fi
  fi
  CREW_CARD_SYNC=1
  printf '%s\n' "$id"
}

# Record a resolution block beneath any leading active hold-set stamp,
# preserving the previous body below it and archiving the pristine original.
# Successful closure removes the stamp to restore resolution-first ordering.
write_resolution_record() {  # <task-id> <mode> <shown-body> [<stored-hold-reason>]
  local id=$1 mode=$2 body=$3 new_body tmp hold_set
  new_body=$(resolution_block "$mode" "${4:-}")
  body=$(decode_shown_value "$body") \
    || fail "could not decode the existing body for $id"
  hold_set=$(body_hold_set_timestamp "$body")
  if [ -n "$hold_set" ]; then
    body=${body#"Captain hold set: $hold_set"}
    case "$body" in
      $'\n\n'*) body=${body#$'\n\n'} ;;
      $'\n'*) body=${body#$'\n'} ;;
    esac
    new_body=$(printf 'Captain hold set: %s\n\n%s' "$hold_set" "$new_body")
  fi
  if [ -n "$body" ]; then
    new_body=$(printf '%s\n\n%s' "$new_body" "$body")
  fi
  tmp=$(umask 077; mktemp "${TMPDIR:-/tmp}/fm-captain-hold-body.XXXXXX") \
    || fail "cannot stage the resolution record"
  if ! printf '%s\n' "$new_body" > "$tmp"; then
    rm -f -- "$tmp"
    fail "cannot stage the resolution record for $id"
  fi
  if ! tasks_axi update "$id" --body-file "$tmp" --archive-body >/dev/null; then
    rm -f -- "$tmp"
    fail "could not record the captain decision on $id"
  fi
  rm -f -- "$tmp"
}

report_retained_artifact_failure() {  # <task-id> <marker-path>
  printf 'fm-captain-hold: cannot apply the artifact recorded for %s in %s: %s\n' \
    "$1" "$2" "${FM_BACKLOG_TRANSITION_ERROR:-no reason reported}" >&2
}

apply_pending_retained_artifact() {  # <task-id>
  local id=$1 marker label
  local -a args=()
  RETAINED_CLOSE_ARGS=()
  marker=$(fm_backlog_close_marker_path "$STATE" "$id") || return 1
  [ -e "$marker" ] || [ -L "$marker" ] || return 0
  fm_backlog_close_marker_validate "$marker" "$DATA" "$id" "$STATE" \
    || { report_retained_artifact_failure "$id" "$marker"; return 1; }
  [ "$FM_BACKLOG_CLOSE_VALIDATED_MODE" = retain ] || return 0
  args=("${FM_BACKLOG_CLOSE_VALIDATED_ARGS[@]+"${FM_BACKLOG_CLOSE_VALIDATED_ARGS[@]}"}")
  case "${args[0]-}" in
    --pr|--report)
      if [ "${args[0]}" = --pr ] && label=$(fm_backlog_pr_note_label "${args[1]-}"); then
        RETAINED_CLOSE_ARGS=(--note "$label ${args[1]}")
        return 0
      fi
      fm_backlog_row_artifact_supported "$id" "${args[@]}" || return 0
      fm_backlog_mutate "$DATA" update "$id" "${args[@]}" \
        || { report_retained_artifact_failure "$id" "$marker"; return 1; }
      ;;
  esac
}

# A captain hold is released only in an attended session. The away daemon flag
# (state/.afk, bin/fm-wake-lib.sh fm_afk_mode) and the posture record
# (state/.afk-contract, bin/fm-afk-contract.sh mode) are both read: either one
# reading away refuses, a quiet record is a present captain, and no record is
# attended. The check runs before any write, so a refusal leaves the hold and
# the body untouched.
RELEASE_AWAY_REASON='the away-posture record exists, and a captain hold is released only by the captain in an attended session; retry --release after the return archives the record'
release_attended() {
  if [ -e "$STATE/.afk" ] && [ "$(fm_afk_mode "$STATE")" = away ]; then
    return 1
  fi
  ! fm_afk_contract_away_present "$STATE"
}

close_answered() {  # <task-id> <release-0-or-1>
  if [ "$2" = 1 ]; then
    tasks_axi unhold "$1" >/dev/null
  else
    apply_pending_retained_artifact "$1" || return 1
    tasks_axi "done" "$1" "${RETAINED_CLOSE_ARGS[@]+"${RETAINED_CLOSE_ARGS[@]}"}" >/dev/null
  fi
}

# Restore resolution-first ordering once a call has ended: drop the leading
# hold-set stamp, the key line the ended call followed, and, unless the row
# stays parked, bin/fm-parked-pile.sh's record line. Idempotent, so an
# exact retry finishes a normalization an earlier run left unfinished.
normalize_resolved_body() {  # <task-id>
  local id=$1 show body existing new_body tmp
  task_show_or_fail "$id" "task $id disappeared after closing"
  body=$(decode_shown_value "$(show_field "$show" body)") \
    || fail "could not decode the closed body for $id"
  new_body=$body
  existing=$(body_hold_set_timestamp "$new_body")
  if [ -n "$existing" ]; then
    new_body=${new_body#"Captain hold set: $existing"}
    case "$new_body" in
      $'\n\n'*) new_body=${new_body#$'\n\n'} ;;
      $'\n'*) new_body=${new_body#$'\n'} ;;
    esac
  fi
  case $'\n'"$new_body" in
    *$'\nCaptain hold key: '*)
      new_body=$(printf '%s\n' "$new_body" | awk '!/^Captain hold key: /' \
        | awk 'NF || started { started = 1; print }')
      ;;
  esac
  if printf '%s\n' "$new_body" | grep -Eq "$FM_PARKED_RECORD_RE" \
    && { [ "$(show_field "$show" state)" = "done" ] || [ "$(show_field_value "$show" held)" != yes ] \
      || [ "$(show_field_value "$show" hold_kind)" != parked ]; }; then
    new_body=$(printf '%s\n' "$new_body" | grep -Ev "$FM_PARKED_RECORD_RE" \
      | awk 'NF { for (; blank > 0; blank--) print ""; print; started = 1; next } started { blank++ }')
  fi
  [ "$new_body" != "$body" ] || return 0
  tmp=$(umask 077; mktemp "${TMPDIR:-/tmp}/fm-captain-hold-normalize.XXXXXX") \
    || fail "cannot stage the closed body for $id"
  if ! printf '%s\n' "$new_body" > "$tmp" \
    || ! tasks_axi update "$id" --body-file "$tmp" >/dev/null; then
    rm -f -- "$tmp"
    fail "could not restore the resolution record ordering for $id"
  fi
  rm -f -- "$tmp"
}

command_answer() {
  local id=${1:-} decision_file='' release=0 show state hold_kind body outcome recorded_mode occurrence
  [ "$#" -ge 1 ] || { usage >&2; exit 2; }
  shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --decision-file) shift; decision_file=${1:-} ;;
      --release) release=1 ;;
      *) usage >&2; exit 2 ;;
    esac
    shift
  done
  validate_slug task-id "$id"
  if [ "$release" = 1 ] && ! release_attended; then
    fail "task $id stays held: $RELEASE_AWAY_REASON"
  fi
  load_decision "$decision_file"
  acquire_task_control_lock "$id"
  if [ "$release" = 1 ]; then
    fm_afk_contract_lock_hold "$STATE" || fail "task $id stays held: the away-posture record is locked"
    release_attended || fail "task $id stays held: $RELEASE_AWAY_REASON"
  fi
  require_tasks_axi
  task_show "$id" || fail "captain-held task $id is absent from this home's configured backlog (data directory $DATA)"
  show=$TASK_SHOW_OUTPUT
  state=$(show_field "$show" state)
  hold_kind=$(show_field_value "$show" hold_kind)
  body=$(show_field "$show" body)
  if [ "$release" = 1 ]; then outcome=released; else outcome=answered; fi
  # The occurrence the parent line names: the record about to be written is
  # one past those already in the body, and a retry names the newest one.
  occurrence=$(( $(resolution_record_count "$body") + 1 ))

  if [ "$state" = "done" ]; then
    if body_has_resolution_record "$body"; then
      # An exact compatible retry is an idempotent no-op; drift is rejected.
      [ "$(recorded_decision_digest "$body" || true)" = "$DECISION_DIGEST" ] \
        || fail "captain-held task $id records a different captain decision"
      recorded_mode=$(recorded_resolution_mode "$body" || true)
      closed_answer_replay_mode_compatible "$recorded_mode" "$body" \
        || fail "task $id records this resolution with mode ${recorded_mode:-unknown}; it is not a captain-answer replay"
      [ "$release" = 0 ] \
        || fail "task $id records this answer with mode ${recorded_mode:-unknown}; --release cannot reopen a closed task"
      normalize_resolved_body "$id"
      if [ "$recorded_mode" = repaired ]; then
        publish_parent_resolution_then_retire "$id" $((occurrence - 1)) "answered (repaired)"
      else
        publish_parent_resolution_then_retire "$id" $((occurrence - 1)) answered
      fi
      printf 'answered: %s\n' "$id"
      return 0
    fi
    [ "$release" = 0 ] || fail "task $id is already closed; --release cannot reopen it"
    # Closed outside this script: record the captain's answer retroactively.
    # tasks-axi keeps hold_kind through a close, so it is the surviving proof
    # this really was the captain's item rather than ordinary finished work.
    [ "$hold_kind" = captain ] \
      || fail "task $id was never held for the captain; nothing to record an answer on"
    write_resolution_record "$id" repaired "$body" "$(show_field_value "$show" hold_reason)"
    normalize_resolved_body "$id"
    task_show "$id" || fail "task $id disappeared while recording the answer"
    show=$TASK_SHOW_OUTPUT
    [ "$(show_field "$show" state)" = "done" ] || fail "recording the answer reopened closed task $id"
    body_has_resolution_record "$(show_field "$show" body)" \
      || fail "captain-held task $id did not retain its durable resolution record"
    publish_parent_resolution_then_retire "$id" "$occurrence" "answered (repaired)"
    printf 'repaired: %s\n' "$id"
    return 0
  fi

  if captain_or_parked_hold "$hold_kind"; then
    # Actively the captain's item (a date-expired hold keeps its annotations
    # and stays answerable), or one he parked. A matching record means an interrupted close to
    # finish; a different digest is a NEW answer on a re-held task and gets
    # its own record on top. Either way the close mode is the caller's flag,
    # checked against an interrupted close's recorded mode so a retry cannot
    # silently flip a release into a close.
    if body_has_resolution_record "$body" \
      && [ "$(recorded_decision_digest "$body" || true)" = "$DECISION_DIGEST" ]; then
      recorded_mode=$(recorded_resolution_mode "$body" || true)
      case "$recorded_mode" in
        released) [ "$release" = 1 ] || fail "task $id records this answer as a release; retry with --release" ;;
        answered|routed) [ "$release" = 0 ] || fail "task $id records this answer as a close; retry without --release" ;;
        *) fail "task $id records this resolution with mode ${recorded_mode:-unknown}; it is not a captain-answer replay" ;;
      esac
      if ! close_answered "$id" "$release"; then
        fail "could not close answered captain-held task $id"
      fi
      normalize_resolved_body "$id"
      publish_parent_resolution_then_retire "$id" $((occurrence - 1)) "$outcome"
      printf '%s: %s\n' "$outcome" "$id"
      return 0
    fi
    write_resolution_record "$id" "$outcome" "$body" "$(show_field_value "$show" hold_reason)"
    if ! close_answered "$id" "$release"; then
      fail "could not close answered captain-held task $id"
    fi
    normalize_resolved_body "$id"
    task_show "$id" || fail "task $id disappeared after closing"
    show=$TASK_SHOW_OUTPUT
    body_has_resolution_record "$(show_field "$show" body)" \
      || fail "captain-held task $id did not retain its durable resolution record"
    publish_parent_resolution_then_retire "$id" "$occurrence" "$outcome"
    printf '%s: %s\n' "$outcome" "$id"
    return 0
  fi

  # Not held and not closed: only an already-recorded release replays cleanly.
  if body_has_resolution_record "$body"; then
    recorded_mode=$(recorded_resolution_mode "$body" || true)
    [ "$(recorded_decision_digest "$body" || true)" = "$DECISION_DIGEST" ] \
      || fail "task $id records a different captain decision with mode ${recorded_mode:-unknown}"
    [ "$recorded_mode" = released ] && [ "$release" = 1 ] \
      || fail "task $id records this answer with mode ${recorded_mode:-unknown}; replay requires matching --release"
    normalize_resolved_body "$id"
    publish_parent_resolution_then_retire "$id" $((occurrence - 1)) released
    printf 'released: %s\n' "$id"
    return 0
  fi
  fail "task $id is not held for the captain; hold it first or name the right task"
}

# --- the one keyed-answer intake, and the source bindings that feed it --------

BINDING_DIR="$STATE/decision-bindings"
BINDING_SCHEMA=fm-decision-binding.v1

validate_source_id() {  # <source-id>
  validate_slug source-id "$1"
  [ "${#1}" -le 64 ] || fail "source-id must be at most 64 characters: $1"
}

binding_path() { printf '%s/%s.origin\n' "$BINDING_DIR" "$1"; }

# The stored binding value, or empty when the source is unbound. An unreadable
# or wrong-schema record is a hard error rather than a silent "unbound":
# feeding nothing is the safe direction only when it is a deliberate choice,
# never when it is a corrupted record.
read_binding() {  # <source-id>
  local path origin schema
  path=$(binding_path "$1")
  [ -e "$path" ] || return 0
  [ -f "$path" ] && [ ! -L "$path" ] || fail "decision binding is unsafe: $path"
  schema=$(sed -n 's/^schema=//p' "$path" | head -1)
  [ "$schema" = "$BINDING_SCHEMA" ] || fail "decision binding has an incompatible schema: $path"
  origin=$(sed -n 's/^origin=//p' "$path" | head -1)
  if [ "$origin" != "$BINDING_ANY" ]; then
    case "$origin" in
      ''|*[!A-Za-z0-9._-]*) fail "decision binding has an invalid origin id: $path" ;;
    esac
  fi
  printf '%s\n' "$origin"
}

command_bind() {
  local source=${1:-} origin=${2:-} dest tmp
  [ "$#" -ge 1 ] && [ "$#" -le 2 ] || { usage >&2; exit 2; }
  validate_source_id "$source"
  if [ -z "$origin" ] || [ "$origin" = --any-origin ]; then
    origin=$BINDING_ANY
  else
    validate_slug legacy-origin "$origin"
  fi
  (umask 077; mkdir -p "$BINDING_DIR") || fail "cannot create $BINDING_DIR"
  [ -d "$BINDING_DIR" ] && [ ! -L "$BINDING_DIR" ] || fail "decision binding dir is unsafe: $BINDING_DIR"
  dest=$(binding_path "$source")
  tmp=$(umask 077; mktemp "$BINDING_DIR/.origin.XXXXXX") || fail "cannot stage the decision binding"
  if ! { printf 'schema=%s\norigin=%s\n' "$BINDING_SCHEMA" "$origin" > "$tmp" \
    && chmod 0600 "$tmp" && mv -f -- "$tmp" "$dest"; }; then
    rm -f -- "$tmp"
    fail "cannot record the decision binding for $source"
  fi
  printf 'bound: %s -> %s\n' "$source" "$origin"
}

command_unbind() {
  local source=${1:-}
  [ "$#" -eq 1 ] || { usage >&2; exit 2; }
  validate_source_id "$source"
  rm -f -- "$(binding_path "$source")"
  printf 'unbound: %s\n' "$source"
}

command_binding() {
  local source=${1:-} origin
  [ "$#" -eq 1 ] || { usage >&2; exit 2; }
  validate_source_id "$source"
  origin=$(read_binding "$source") || exit 1
  [ -n "$origin" ] || return 1
  printf '%s\n' "$origin"
}

# The durable captain decision one keyed answer records. Pure function of its
# inputs, so the same answer delivered twice is idempotent rather than a
# conflicting decision.
keyed_decision_text() {  # <source> <task-id> <answer> <label>
  printf 'Captain answered this call through %s.\n' "$1"
  printf 'Task: %s\n' "$2"
  printf 'Answer: %s\n' "$3"
  [ -z "$4" ] || printf 'Answer as shown to the captain: %s\n' "$4"
}

legacy_keyed_decision_text() {  # <source> <key> <answer> <label>
  printf 'Captain answered this decision through %s.\n' "$1"
  printf 'Decision key: %s\n' "$2"
  printf 'Answer: %s\n' "$3"
  [ -z "$4" ] || printf 'Answer as shown to the captain: %s\n' "$4"
}

sanitize_field() {  # <text>
  printf '%s' "$1" | tr '\n\r\t' '   ' | LC_ALL=C tr -d '\000-\037\177' | cut -c1-512
}

sanitize_reconcile_provenance() {
  printf '%s' "$1" | tr '\n\r\t' '   ' | LC_ALL=C tr -d '\000-\037\177' | cut -c1-1024
}

command_answers() {
  local origin='' source='' row rest key answer label mode id show state hold_kind body digest legacy_digest legacy_key
  local recorded_digest recorded_mode occurrence tmp err closed=0 skipped=0 reason release_flag tab=$'\t'
  local resolve_rc
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --source) shift; source=${1:-} ;;
      --any-origin) origin=$BINDING_ANY ;;
      --*) usage >&2; exit 2 ;;
      *)
        [ -z "$origin" ] || { usage >&2; exit 2; }
        origin=$1
        ;;
    esac
    shift
  done
  if [ -n "$origin" ] && [ "$origin" != "$BINDING_ANY" ]; then
    validate_slug legacy-origin "$origin"
  fi
  [ -n "$source" ] || fail "--source provenance is required so the durable decision records where the answer came from"
  source=$(sanitize_field "$source")
  require_tasks_axi
  tmp=$(umask 077; mktemp "${TMPDIR:-/tmp}/fm-keyed-decision.XXXXXX") || fail "cannot stage the captain decision"
  err=$(umask 077; mktemp "${TMPDIR:-/tmp}/fm-keyed-decision-err.XXXXXX") \
    || { rm -f -- "$tmp"; fail "cannot stage the captain decision diagnostics"; }
  while IFS= read -r row; do
    key=${row%%"$tab"*}
    rest=''
    case "$row" in *"$tab"*) rest=${row#*"$tab"} ;; esac
    answer=${rest%%"$tab"*}
    case "$rest" in *"$tab"*) rest=${rest#*"$tab"} ;; *) rest='' ;; esac
    label=${rest%%"$tab"*}
    case "$rest" in *"$tab"*) mode=${rest#*"$tab"} ;; *) mode='' ;; esac
    [ -n "${key:-}" ] || continue
    case "$key" in *[!A-Za-z0-9._-]*) continue ;; esac
    [ "${#key}" -le 128 ] || continue
    answer=$(sanitize_field "${answer:-}")
    [ -n "$answer" ] || continue
    label=$(sanitize_field "${label:-}")
    if [ -f "$CONFIG/hold-answer-words" ]; then
      ! is_blank "$label" || label=''
      if [ -z "$label" ] && is_option_selection "$answer"; then
        printf 'skipped: %s (option %s requires its displayed meaning)\n' "$key" "$answer"
        skipped=$((skipped + 1))
        continue
      fi
    fi
    if [ "$answer" = "$RECONCILE_VALUE" ]; then
      printf 'refused: %s (reconcile requests require a bound captured source)\n' "$key"
      skipped=$((skipped + 1))
      continue
    fi
    release_flag=''
    case "${mode:-}" in
      ''|done) : ;;
      release) release_flag=--release ;;
      *)
        printf 'skipped: %s (unknown close mode %s)\n' "$key" "$(sanitize_field "$mode")"
        skipped=$((skipped + 1))
        continue
        ;;
    esac
    if [ "$release_flag" = --release ] && ! release_attended; then
      printf 'refused: %s (%s)\n' "$key" "$RELEASE_AWAY_REASON"
      skipped=$((skipped + 1))
      continue
    fi
    resolve_rc=0
    id=$(resolve_entry "$origin" "$key" 2>"$err") || resolve_rc=$?
    id=${id%% *}
    if [ "$resolve_rc" = 2 ]; then
      reason=$(tr -d '\n' < "$err")
      printf 'skipped: %s (migrated-hold scan refused%s)\n' "$key" "${reason:+: $reason}"
      skipped=$((skipped + 1))
      continue
    fi
    if [ "$resolve_rc" -ne 0 ]; then
      # resolve_entry runs in a command substitution, so task_show's exit
      # cannot stop this loop; only its status crosses back. 124 means the
      # backend never answered, which is not the same as an unknown key and
      # must not be spent as a skip.
      [ "$resolve_rc" -ne 124 ] \
        || fail "the backlog backend exceeded its read bound resolving $key"
      printf 'skipped: %s (no captain-held task with that id)\n' "$key"
      skipped=$((skipped + 1))
      continue
    fi
    keyed_decision_text "$source" "$id" "$answer" "$label" > "$tmp" \
      || fail "cannot stage the captain decision for $id"
    digest=$(sha256_text "$(cat "$tmp")")
    legacy_digest=''
    if [ "$id" != "$key" ]; then
      legacy_key=$key
    elif { [ -z "$origin" ] || [ "$origin" = "$BINDING_ANY" ]; } \
      && [ "${id#*-decision-}" != "$id" ]; then
      legacy_key=${id#*-decision-}
    else
      legacy_key=''
    fi
    if [ -n "$legacy_key" ]; then
      legacy_digest=$(sha256_text "$(legacy_keyed_decision_text "$source" "$legacy_key" "$answer" "$label")")
    fi
    task_show "$id" || { printf 'skipped: %s (absent)\n' "$id"; skipped=$((skipped + 1)); continue; }
    show=$TASK_SHOW_OUTPUT
    state=$(show_field "$show" state)
    hold_kind=$(show_field_value "$show" hold_kind)
    body=$(show_field "$show" body)
    recorded_digest=$(recorded_decision_digest "$body" || true)
    recorded_mode=$(recorded_resolution_mode "$body" || true)
    if body_has_resolution_record "$body" \
      && { [ "$recorded_digest" = "$digest" ] \
        || { case "$body" in *"Resolution recorded by fm-decision-hold."*) true ;; *) false ;; esac \
          && [ -n "$legacy_digest" ] && [ "$recorded_digest" = "$legacy_digest" ]; }; }; then
      if { [ -z "$release_flag" ] && [ "$state" = "done" ] \
          && closed_answer_replay_mode_compatible "$recorded_mode" "$body"; } \
        || { [ "$release_flag" = --release ] && [ "$state" != "done" ] \
          && ! captain_or_parked_hold "$hold_kind" && [ "$recorded_mode" = released ]; }; then
        occurrence=$(resolution_record_count "$body")
        case "$recorded_mode" in
          repaired) publish_parent_resolution_then_retire "$id" "$occurrence" "answered (repaired)" ;;
          released) publish_parent_resolution_then_retire "$id" "$occurrence" released ;;
          *) publish_parent_resolution_then_retire "$id" "$occurrence" answered ;;
        esac
        printf 'closed: %s\n' "$id"
        closed=$((closed + 1))
        continue
      fi
    fi
    if [ "$state" = "done" ]; then
      printf 'skipped: %s (already closed)\n' "$id"
      skipped=$((skipped + 1))
      continue
    fi
    if ! captain_or_parked_hold "$hold_kind"; then
      printf 'skipped: %s (not held for the captain)\n' "$id"
      skipped=$((skipped + 1))
      continue
    fi
    # shellcheck disable=SC2086  # release_flag is empty or a single literal flag.
    if "$0" answer "$id" --decision-file "$tmp" $release_flag </dev/null >/dev/null 2>"$err"; then
      # A parent-channel delivery problem is reported on stderr by the answer
      # path even when the close succeeded; keep it visible.
      [ ! -s "$err" ] || cat "$err" >&2
      printf 'closed: %s\n' "$id"
      closed=$((closed + 1))
    else
      reason=$(tr -d '\n' < "$err" | sed 's/^fm-captain-hold: //')
      printf 'skipped: %s (%s)\n' "$id" "$reason"
      skipped=$((skipped + 1))
    fi
  done
  rm -f -- "$tmp" "$err"
  printf 'answers: closed=%s skipped=%s\n' "$closed" "$skipped"
  [ "$skipped" -eq 0 ]
}

# --- reconcile: verify latest state, then close with evidence or annotate ----
#
# The semantics are owned by docs/captain-hold-lifecycle.md; this section owns
# the durable record and the two terminal operations that retire it. Nothing
# here closes a captain call on the strength of a reconcile alone: `close`
# demands the evidence that made the call moot, and `note` leaves it open.

RECONCILE_DIR="$STATE/reconcile-requests"
RECONCILE_SCHEMA=fm-reconcile-request.v1
RECONCILE_VALUE=reconcile

reconcile_request_path() { printf '%s/%s.request\n' "$RECONCILE_DIR" "$1"; }

# Idempotent per task: a repeated reconcile keeps the one request and its
# original timestamp, so a re-delivered board answer never resets the clock on
# an obligation that is already open.
reconcile_request_record() {  # <task-id> <provenance>
  local id=$1 source=$2 path tmp
  path=$(reconcile_request_path "$id")
  [ ! -e "$path" ] || return 0
  (umask 077; mkdir -p "$RECONCILE_DIR") || return 1
  [ -d "$RECONCILE_DIR" ] && [ ! -L "$RECONCILE_DIR" ] || return 1
  tmp=$(umask 077; mktemp "$RECONCILE_DIR/.request.XXXXXX") || return 1
  if {
    printf 'schema=%s\n' "$RECONCILE_SCHEMA"
    printf 'task=%s\n' "$id"
    printf 'requested=%s\n' "${FM_CAPTAIN_HOLD_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}"
    printf 'source=%s\n' "$(sanitize_reconcile_provenance "$source")"
  } > "$tmp" && chmod 0600 "$tmp" && mv -f -- "$tmp" "$path"; then
    return 0
  fi
  rm -f -- "$tmp"
  return 1
}

reconcile_request_read() {  # <task-id>; sets RECONCILE_REQUESTED/RECONCILE_SOURCE
  local id=$1 path schema task
  path=$(reconcile_request_path "$id")
  [ -f "$path" ] && [ ! -L "$path" ] || return 1
  schema=$(sed -n 's/^schema=//p' "$path" | head -1)
  [ "$schema" = "$RECONCILE_SCHEMA" ] || fail "reconcile request has an incompatible schema: $path"
  task=$(sed -n 's/^task=//p' "$path" | head -1)
  [ "$task" = "$id" ] || fail "reconcile request names a different task: $path"
  RECONCILE_REQUESTED=$(sed -n 's/^requested=//p' "$path" | head -1)
  RECONCILE_SOURCE=$(sed -n 's/^source=//p' "$path" | head -1)
}

reconcile_request_retire() {  # <task-id>
  rm -f -- "$(reconcile_request_path "$1")" \
    || fail "could not retire the pending reconcile request for $1"
}

publish_parent_resolution_then_retire() {  # <task-id> <occurrence> <note>
  local id=$1 occurrence=$2 note=$3 request
  request=$(reconcile_request_path "$id")
  publish_parent_hold "$id" "$occurrence" resolved "$note"
  if [ -e "$request" ] && [ "$PARENT_HOLD_PUBLISHED" != 1 ]; then
    fail "could not publish the answered captain-held task $id to its parent"
  fi
  reconcile_request_retire "$id"
}

command_reconcile_requests() {
  local source_id='' source='' origin row id note provenance show show_status=0 created=0 skipped=0 tab=$'\t'
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --source-id) shift; source_id=${1:-} ;;
      --source) shift; source=${1:-} ;;
      *) usage >&2; exit 2 ;;
    esac
    shift
  done
  validate_source_id "$source_id"
  [ -n "$source" ] || fail "--source provenance is required"
  origin=$(read_binding "$source_id") || fail "cannot verify the binding for source $source_id"
  [ -n "$origin" ] || fail "source $source_id is not bound; no reconcile requests were created"
  require_tasks_axi
  while IFS= read -r row; do
    id=${row%%"$tab"*}
    note=''
    case "$row" in *"$tab"*) note=${row#*"$tab"} ;; esac
    [ -n "$id" ] || continue
    case "$id" in
      *[!A-Za-z0-9._-]*) printf 'refused: %s (invalid task id)\n' "$id"; skipped=$((skipped + 1)); continue ;;
    esac
    [ "${#id}" -le 128 ] \
      || { printf 'refused: %s (task id is too long)\n' "$id"; skipped=$((skipped + 1)); continue; }
    acquire_task_control_lock "$id"
    show_status=0
    show=''
    task_show "$id" || show_status=$?
    [ "$show_status" -ne 0 ] || show=$TASK_SHOW_OUTPUT
    if [ "$show_status" -eq 124 ]; then
      fail "the backlog backend exceeded its read bound reading $id"
    fi
    if [ -z "$show" ]; then
      printf 'refused: %s (absent)\n' "$id"
      skipped=$((skipped + 1))
    elif [ "$(show_field "$show" state)" = "done" ]; then
      printf 'refused: %s (already closed)\n' "$id"
      skipped=$((skipped + 1))
    elif [ "$(show_field_value "$show" hold_kind)" != captain ]; then
      printf 'refused: %s (not held for the captain)\n' "$id"
      skipped=$((skipped + 1))
    else
      provenance=$source
      [ -z "$note" ] || provenance="$source; captain note: $(sanitize_field "$note")"
      if reconcile_request_record "$id" "$provenance"; then
        printf 'reconcile: %s\n' "$id"
        created=$((created + 1))
      else
        printf 'refused: %s (cannot record the reconcile request)\n' "$id"
        skipped=$((skipped + 1))
      fi
    fi
    release_task_control_lock || fail "cannot release task control for $id"
  done
  printf 'reconcile-requests: created=%s skipped=%s\n' "$created" "$skipped"
  [ "$skipped" -eq 0 ]
}

pr_hold_fingerprint() { # <show-output>
  local links=, word title=''
  local -a words=()
  # The markdown backend shows structured links inside the title, and linking a
  # follow-up PR or a retained report does not change the question.
  IFS=, read -r -a words <<< "$(show_field_value "$1" links)"
  for word in ${words[@]+"${words[@]}"}; do links="$links${word#*:},"; done
  read -r -a words <<< "$(show_field_value "$1" title)"
  for word in ${words[@]+"${words[@]}"}; do
    case "$links" in *,"$word",*) ;; *) title="$title $word" ;; esac
  done
  sha256_text "$(show_field "$1" hold_reason)
$title
$(body_hold_set_timestamp "$(show_field_value "$1" body)")
$(resolution_record_count "$(show_field "$1" body)")"
}

command_pr_policy() {
  local id=${1:-} url=${2:-} event=${3:-} action=${4:-} show dir tmp occurrence fingerprint
  [ "$#" -eq 4 ] || { usage >&2; exit 2; }
  [ -f "$CONFIG/hold-pr-settle" ] || fail 'config/hold-pr-settle is required'
  validate_slug task-id "$id"
  jq -ne --arg url "$url" '$url | test("^https://github[.]com/[A-Za-z0-9-]+/[A-Za-z0-9._-]+/pull/[1-9][0-9]*$")' >/dev/null \
    || fail 'pr-policy requires a canonical github.com PR URL'
  case "$event" in merged|closed|terminal) ;; *) fail 'event must be merged, closed, or terminal' ;; esac
  case "$action" in close|release) ;; *) fail 'action must be close or release' ;; esac
  acquire_task_control_lock "$id"
  require_tasks_axi
  command_open "$id" || fail "task $id is not an open captain hold"
  tasks_axi update "$id" --pr "$url" >/dev/null || fail "could not link the PR on $id"
  task_show_or_fail "$id" "task $id disappeared while declaring its PR policy"
  fingerprint=$(pr_hold_fingerprint "$show")
  occurrence=$(( $(resolution_record_count "$(show_field "$show" body)") + 1 ))
  dir="$DATA/$id"
  [ ! -L "$dir" ] || fail 'PR policy directory is a symlink'
  mkdir -p "$dir"
  [ ! -L "$dir/hold-pr-policy.json" ] || fail 'PR policy is a symlink'
  [ ! -e "$dir/hold-pr-policy.json" ] || [ -f "$dir/hold-pr-policy.json" ] || fail 'PR policy is not a regular file'
  tmp=$(umask 077; mktemp "$dir/.hold-pr-policy.XXXXXX")
  jq -n --arg task "$id" --arg url "$url" --arg on "$event" --arg action "$action" \
    --arg fingerprint "$fingerprint" --argjson occurrence "$occurrence" \
    '{schema:"fm-hold-pr.v1",task:$task,url:$url,on:$on,action:$action,fingerprint:$fingerprint,occurrence:$occurrence}' > "$tmp"
  mv -f -- "$tmp" "$dir/hold-pr-policy.json"
  printf 'pr-policy: %s %s %s %s\n' "$id" "$url" "$event" "$action"
}

command_settle_pr() {
  local id=${1:-} url=${2:-} policy record show body event action mode occurrence observed fingerprint evidence
  [ "$#" -eq 2 ] || { usage >&2; exit 2; }
  [ -f "$CONFIG/hold-pr-settle" ] || return 0
  validate_slug task-id "$id"
  policy="$DATA/$id/hold-pr-policy.json"
  [ -f "$policy" ] || return 0
  # An answer can hold this lock for minutes while it waits on the away record;
  # the poll that calls this is cut after 30 seconds, so a busy task defers.
  CAPTAIN_CONTROL_LOCK="$STATE/.control-$id.lock"
  fm_lock_acquire_wait_bounded "$CAPTAIN_CONTROL_LOCK" 1 2>/dev/null || return 0
  CAPTAIN_CONTROL_LOCK_HELD=1
  [ -f "$policy" ] || return 0
  [ ! -L "$DATA/$id" ] && [ ! -L "$policy" ] || fail 'unsafe PR policy path'
  jq -e --arg task "$id" '.schema == "fm-hold-pr.v1" and .task == $task
    and (.on | IN("merged","closed","terminal")) and (.action | IN("close","release"))
    and (.fingerprint | test("^[a-f0-9]{64}$"))
    and (.occurrence | type == "number" and . > 0 and floor == .)' "$policy" >/dev/null \
    || fail "invalid PR settlement policy for $id"
  [ "$(jq -r .url "$policy")" = "$url" ] || return 0
  record="$DATA/$id/contributions.json"
  [ -f "$record" ] && [ ! -L "$record" ] || return 0
  jq -L "$SCRIPT_DIR" -e --arg task "$id" 'include "fm-contributions"; valid_record and .task == $task' "$record" >/dev/null \
    || fail "invalid forge evidence for $id"
  evidence=$(jq -c --arg url "$url" '[.records[] | select(.url == $url and .kind == "pr" and .error == null
    and .retired == null and .checked_at != null and (.observation.state | IN("merged","closed")))] | first // empty' "$record")
  [ -n "$evidence" ] || return 0
  event=$(printf '%s' "$evidence" | jq -r .observation.state)
  case "$(jq -r .on "$policy")" in
    "$event"|terminal) ;;
    *)
      rm -f -- "$policy"
      fail "dropped the PR policy for $id: the PR is $event and can no longer reach the declared event; the hold stays open"
      ;;
  esac
  observed=$(printf '%s' "$evidence" | jq -r .checked_at)
  action=$(jq -r .action "$policy")
  if [ "$action" = release ]; then
    release_attended && fm_afk_contract_lock_hold "$STATE" 1 2>/dev/null && release_attended || return 0
  fi
  occurrence=$(jq -r .occurrence "$policy")
  fingerprint=$(jq -r .fingerprint "$policy")
  if [ "$action" = close ]; then mode=forge-closed; else mode=forge-released; fi
  DECISION_TEXT="Forge PR $event: $url
Observed at: $observed
Settlement policy: $(jq -r .on "$policy") -> $action"
  DECISION_DIGEST=$(sha256_text "$DECISION_TEXT")
  require_tasks_axi
  task_show_or_fail "$id" "task $id is absent while settling its PR hold"
  body=$(show_field "$show" body)
  if [ "$(recorded_decision_digest "$body" || true)" = "$DECISION_DIGEST" ] \
    && [ "$(recorded_resolution_mode "$body" || true)" = "$mode" ] \
    && [ "$(resolution_record_count "$body")" = "$occurrence" ]; then
    : # Resume an interrupted settlement after its evidence was recorded.
  else
    if [ "$(show_field "$show" state)" = "done" ] || ! captain_or_parked_hold "$(show_field_value "$show" hold_kind)"; then
      rm -f -- "$policy"
      return 0
    fi
    if [ "$(pr_hold_fingerprint "$show")" != "$fingerprint" ]; then
      rm -f -- "$policy"
      fail "dropped the PR policy for $id: its question changed after the policy was declared; the hold stays open"
    fi
    write_resolution_record "$id" "$mode" "$body"
  fi
  CARD_SYNC_DETACHED=1
  if [ "$action" = close ]; then close_answered "$id" 0
  elif [ "$(show_field_value "$show" hold_kind)" != parked ]; then tasks_axi unhold "$id" >/dev/null; fi
  normalize_resolved_body "$id"
  publish_parent_hold "$id" "$occurrence" resolved "PR $event: $url ($action)"
  [ "$PARENT_HOLD_PUBLISHED" = 1 ] || fail "could not publish PR settlement for $id"
  reconcile_request_retire "$id"
  rm -f -- "$policy"
  printf 'pr-settled: %s %s %s %s\n' "$id" "$url" "$event" "$action"
}

command_reconcile() {
  local action=${1:-}
  [ "$#" -ge 1 ] || { usage >&2; exit 2; }
  shift
  case "$action" in
    list)    reconcile_list "$@" ;;
    close)   reconcile_close "$@" ;;
    note)    reconcile_note "$@" ;;
    *) usage >&2; exit 2 ;;
  esac
}

reconcile_list() {
  local path id count=0
  [ "$#" -eq 0 ] || { usage >&2; exit 2; }
  [ -d "$RECONCILE_DIR" ] || { printf 'reconcile-requests: 0\n'; return 0; }
  for path in "$RECONCILE_DIR"/*.request; do
    [ -e "$path" ] || continue
    id=${path##*/}; id=${id%.request}
    RECONCILE_REQUESTED=''
    RECONCILE_SOURCE=''
    reconcile_request_read "$id" || continue
    printf '%s\trequested=%s\tsource=%s\n' "$id" "$RECONCILE_REQUESTED" "$RECONCILE_SOURCE"
    count=$((count + 1))
  done
  printf 'reconcile-requests: %s\n' "$count"
}

# The moot outcome. The evidence is what closes the call, and the `reconciled`
# resolution mode is what keeps the record from claiming the captain answered.
reconcile_close() {
  local id=${1:-} evidence_file='' show state hold_kind body occurrence recorded_mode
  [ "$#" -ge 1 ] || { usage >&2; exit 2; }
  shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --evidence-file) shift; evidence_file=${1:-} ;;
      *) usage >&2; exit 2 ;;
    esac
    shift
  done
  validate_slug task-id "$id"
  CREW_CARD_SYNC=1
  [ -n "$evidence_file" ] || fail "--evidence-file is required; a moot call closes on evidence, never on assertion"
  load_decision "$evidence_file"
  acquire_task_control_lock "$id"
  reconcile_request_read "$id" \
    || fail "task $id has no pending board-created reconcile request"
  require_tasks_axi
  task_show_or_fail "$id" "captain-held task $id is absent from this home's configured backlog (data directory $DATA)"
  state=$(show_field "$show" state)
  hold_kind=$(show_field_value "$show" hold_kind)
  body=$(show_field "$show" body)
  occurrence=$(( $(resolution_record_count "$body") + 1 ))
  if [ "$state" = "done" ]; then
    # An exact retry finishes an interrupted close and stays idempotent; a
    # different evidence text on an already closed call is refused.
    body_has_resolution_record "$body" \
      || fail "task $id is already closed with no resolution record; use answer to record what closed it"
    [ "$(recorded_decision_digest "$body" || true)" = "$DECISION_DIGEST" ] \
      || fail "task $id records a different resolution; it cannot be reconciled again"
    [ "$(recorded_resolution_mode "$body" || true)" = reconciled ] \
      || fail "task $id was not closed by reconciliation"
    occurrence=$(resolution_record_count "$body")
    normalize_resolved_body "$id"
    publish_parent_hold "$id" "$occurrence" resolved reconciled
    [ "$PARENT_HOLD_PUBLISHED" = 1 ] \
      || fail "could not publish the reconciled captain-held task $id to its parent"
    reconcile_request_retire "$id"
    printf 'reconciled: %s\n' "$id"
    return 0
  fi
  [ "$hold_kind" = captain ] \
    || fail "task $id is not held for the captain; there is no captain call to reconcile"
  if body_has_resolution_record "$body" \
    && [ "$(recorded_decision_digest "$body" || true)" = "$DECISION_DIGEST" ]; then
    recorded_mode=$(recorded_resolution_mode "$body" || true)
    [ "$recorded_mode" = reconciled ] \
      || fail "task $id records this resolution with mode ${recorded_mode:-unknown}; it is not a reconciliation retry"
    occurrence=$(resolution_record_count "$body")
  else
    write_resolution_record "$id" reconciled "$body"
  fi
  close_answered "$id" 0 || fail "could not close reconciled captain-held task $id"
  normalize_resolved_body "$id"
  task_show_or_fail "$id" "task $id disappeared after closing"
  body_has_resolution_record "$(show_field "$show" body)" \
    || fail "captain-held task $id did not retain its durable resolution record"
  publish_parent_hold "$id" "$occurrence" resolved reconciled
  [ "$PARENT_HOLD_PUBLISHED" = 1 ] \
    || fail "could not publish the reconciled captain-held task $id to its parent"
  reconcile_request_retire "$id"
  printf 'reconciled: %s\n' "$id"
}

# The still-active outcome. The hold survives, so the call stays the captain's
# and stays on Captain's Call, now carrying what the re-check found.
reconcile_note() {
  local id=${1:-} note_file='' note show body stamp tmp note_digest marker
  [ "$#" -ge 1 ] || { usage >&2; exit 2; }
  shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --note-file) shift; note_file=${1:-} ;;
      *) usage >&2; exit 2 ;;
    esac
    shift
  done
  validate_slug task-id "$id"
  [ -n "$note_file" ] || fail "--note-file is required; leaving a call open records what the re-check found"
  [ -f "$note_file" ] || fail "note file does not exist: $note_file"
  note=$(cat "$note_file")
  [ -n "$note" ] || fail "note file must not be empty"
  [ "$(printf '%s' "$note" | LC_ALL=C wc -c | tr -d ' ')" -le 8192 ] \
    || fail "note file exceeds 8192 bytes"
  acquire_task_control_lock "$id"
  reconcile_request_read "$id" \
    || fail "task $id has no pending board-created reconcile request"
  require_tasks_axi
  command_open "$id" \
    || fail "task $id is not an open captain call; a note cannot keep a closed call open"
  task_show_or_fail "$id" "captain-held task $id is absent from this home's configured backlog (data directory $DATA)"
  body=$(decode_shown_value "$(show_field "$show" body)") \
    || fail "could not decode the existing body for $id"
  note_digest=$(sha256_text "$note")
  marker="Reconcile request: $RECONCILE_REQUESTED | $RECONCILE_SOURCE | note digest: $note_digest"
  case "$body" in
    *"$marker"*)
      reconcile_request_retire "$id" \
        || fail "could not retire the applied reconcile request for $id"
      command_open "$id" || fail "recording the reconcile note released captain-held task $id"
      printf 'still-open: %s\n' "$id"
      return 0
      ;;
  esac
  stamp=${FM_CAPTAIN_HOLD_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}
  tmp=$(umask 077; mktemp "${TMPDIR:-/tmp}/fm-captain-hold-note.XXXXXX") \
    || fail "cannot stage the reconcile note"
  if ! printf '%s\n\nCaptain hold reconciled: %s\n%s\n%s\n' "$body" "$stamp" "$marker" "$note" > "$tmp"; then
    rm -f -- "$tmp"
    fail "cannot stage the reconcile note for $id"
  fi
  if ! tasks_axi update "$id" --body-file "$tmp" --archive-body >/dev/null; then
    rm -f -- "$tmp"
    fail "could not record the reconcile note on $id"
  fi
  rm -f -- "$tmp"
  reconcile_request_retire "$id" \
    || fail "could not retire the applied reconcile request for $id"
  command_open "$id" || fail "recording the reconcile note released captain-held task $id"
  printf 'still-open: %s\n' "$id"
}

command_complete() {
  local origin=${1:-} meta previous='' supplied='' keys='' entry key status_file open has_meta=0 transfer_rc transfers=() resolved
  local resolved_how attested_by_prefix='' origin_state unrecorded_origin='' moved_origin='' attested tmp
  [ "$#" -ge 2 ] || { usage >&2; exit 2; }
  validate_slug origin-id "$origin"
  shift
  meta="$STATE/$origin.meta"
  [ -f "$meta" ] && has_meta=1
  if [ "$has_meta" = 1 ]; then
    CAPTAIN_META_LOCK=$(fm_meta_lock_path "$meta") || fail "could not resolve task metadata lock"
    fm_lock_acquire_wait "$CAPTAIN_META_LOCK"
    CAPTAIN_META_LOCK_HELD=1
    [ -f "$meta" ] || fail "task metadata disappeared while recording completion"
  fi
  require_tasks_axi
  origin_exists_here "$origin" || fail "origin $origin is not owned by the active home $FM_HOME"
  if [ "$#" -eq 1 ] && [ "$1" = --none ]; then
    supplied=''
  else
    while [ "$#" -gt 0 ]; do
      [ "$1" != --none ] || fail "--none cannot be combined with task ids"
      validate_slug task-id "$1"
      supplied="${supplied}${supplied:+ }$1"
      shift
    done
  fi
  if [ "$has_meta" = 1 ]; then
    previous=$(meta_value "$meta" decision_keys)
  fi
  keys=$(sorted_key_union "$previous" "$supplied")
  if [ -n "$keys" ]; then
    while IFS= read -r entry; do
      [ -n "$entry" ] || continue
      attested=0
      if list_has_key "$previous" "$entry" && ! list_has_key "${supplied// /,}" "$entry"; then
        attested=1
      fi
      resolved=$(verify_entry_durable "$origin" "$entry" "$attested") || exit $?
      origin_state=${resolved##* }
      resolved=${resolved% *}
      resolved_how=${resolved##* }
      resolved=${resolved%% *}
      case "$origin_state" in
        unrecorded) unrecorded_origin="${unrecorded_origin}${unrecorded_origin:+ }$resolved" ;;
        moved:*) moved_origin="${moved_origin}${moved_origin:+ }$resolved (${origin_state#moved:})" ;;
      esac
      if [ "$resolved_how" = migrated-prefix ]; then
        attested_by_prefix="${attested_by_prefix}${attested_by_prefix:+ }$entry=$resolved"
      fi
    done <<EOF
$(printf '%s\n' "$keys" | tr ',' '\n')
EOF
  fi

  status_file="$STATE/$origin.status"
  open=$(status_open_decisions "$status_file")
  if [ -n "$open" ] && [ -z "$keys" ]; then
    fail "origin $origin still has open captain decisions in its status stream; hold a captain task for what remains, or answer them, before attesting --none"
  fi

  if [ "$has_meta" = 1 ]; then
    if [ "$(meta_value "$meta" decisions_reviewed)" != 1 ] || [ "$previous" != "$keys" ]; then
      tmp=$(mktemp "$STATE/.$origin.meta.XXXXXX") \
        || fail "cannot stage the completion record for $origin"
      if ! awk -v keys="$keys" '
          /^(decisions_reviewed|decision_keys)=/ { next }
          /^pr=/ && !done { print "decisions_reviewed=1"; print "decision_keys=" keys; done = 1 }
          { print }
          END { if (!done) { print "decisions_reviewed=1"; print "decision_keys=" keys } }
        ' "$meta" > "$tmp" || ! mv -f -- "$tmp" "$meta"; then
        rm -f -- "$tmp"
        fail "cannot record completion for $origin"
      fi
    fi
    fm_lock_release "$CAPTAIN_META_LOCK"
    CAPTAIN_META_LOCK_HELD=0

    # Transfer every still-open status decision to the durable captain-held
    # inventory so the live status fold does not duplicate the same Captain's
    # Call item. The transfer lines are this home's own bookkeeping closes,
    # written by the turn that just reviewed the inventory, so they go through
    # ONE guarded self-announced append (bin/fm-wake-lib.sh) and do not wake
    # this same session; an append failure still fails this command loudly.
    if [ -n "$keys" ]; then
      while IFS=$'\t' read -r key _verb _summary; do
        [ -n "$key" ] || continue
        transfers+=("captain-held [key=$key]: tracked by $keys")
      done <<EOF
$open
EOF
      if [ "${#transfers[@]}" -gt 0 ]; then
        transfer_rc=0
        fm_wake_status_append_self_announced "$STATE" "$status_file" "${transfers[@]}" || transfer_rc=$?
        [ "$transfer_rc" -ne 2 ] || fail "cannot append the captain-held transfer for $origin"
      fi
    fi
  fi
  printf 'complete: %s captain-call inventory reviewed%s%s%s%s\n' "$origin" "${keys:+ ($keys)}" \
    "${attested_by_prefix:+ [attested through the configured prefix: $attested_by_prefix]}" \
    "${unrecorded_origin:+ [no recorded origin on: $unrecorded_origin; not checked against $origin]}" \
    "${moved_origin:+ [settled after moving to another origin: $moved_origin]}"
  print_origin_board_feedback "$origin"
}

# A captain note on the origin's review board can be the very answer this
# inventory is about, and it reaches only the worker, so completion names any
# the worker has not read (bin/fm-procevent.sh task-board owns what counts).
# Informational: it never changes the completion it follows.
print_origin_board_feedback() {  # <origin>
  local open kind _task a b c
  [ -x "$SCRIPT_DIR/fm-procevent.sh" ] || return 0
  [ -d "$STATE/procevent-inbox" ] || [ -d "$STATE/$1.inbox" ] || return 0
  open=$(FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" \
    "$SCRIPT_DIR/fm-procevent.sh" task-board "$1" 2>/dev/null) || {
    printf 'board: could not read whether %s has unread review-board feedback\n' "$1"
    return 0
  }
  while IFS=$'\t' read -r kind _task a b c; do
    case "$kind" in
      round) printf 'board: %s has not acknowledged round %s of its review board %s; read it with bin/fm-procevent-lavish.sh read %s\n' "$1" "$b" "$a" "$c" ;;
      note) printf 'board: %s has not read board note %s; read it with bin/fm-procevent-lavish.sh read %s\n' "$1" "$a" "$b" ;;
    esac
  done <<EOF
$open
EOF
}

command_verify() {
  local origin=${1:-} meta reviewed keys entry key open resolved
  [ "$#" -eq 1 ] || { usage >&2; exit 2; }
  validate_slug origin-id "$origin"
  meta="$STATE/$origin.meta"
  [ -f "$meta" ] || fail "origin metadata is absent: $meta"
  require_tasks_axi
  reviewed=$(meta_value "$meta" decisions_reviewed)
  [ "$reviewed" = 1 ] || fail "origin $origin has no completed captain-call inventory"
  keys=$(meta_value "$meta" decision_keys)
  if [ -n "$keys" ]; then
    while IFS= read -r entry; do
      [ -n "$entry" ] || continue
      verify_entry_durable "$origin" "$entry" 1 >/dev/null
    done <<EOF
$(printf '%s\n' "$keys" | tr ',' '\n')
EOF
  fi
  open=$(status_open_decisions "$STATE/$origin.status")
  while IFS=$'\t' read -r key _verb _summary; do
    [ -n "$key" ] || continue
    fail "open captain decision $origin/$key is not transferred to the captain-held inventory; re-run complete"
  done <<EOF
$open
EOF
  printf 'verified: %s captain-call inventory\n' "$origin"
}

# --- record divergence ------------------------------------------------------
#
# A captain call can be written down twice, and until now nothing said when
# those two records disagreed. A `resolved [key=...]` line closes the status-log
# fold outright; the structured captain-held task is closed by a SEPARATE act
# (`answer` above). Closing only on the status side therefore looks complete
# there while the durable record still says the captain owes an answer and
# keeps resurfacing it. The defect was never the separation; it was the silence.
#
# `diverged` is a read-only report of that contradiction and nothing else. It
# closes NOTHING. A captain call closed wrongly disappears without review, which
# is strictly worse than the noise this prints, so reconciling a divergence stays
# a human-owned act - and it runs in either direction: record what the captain
# actually said with `answer`, or re-open the status decision when that
# resolution was not the captain's word.
#
# What it flags, and only this: a task that is still open and still carries the
# captain-hold annotations, whose key was closed on the status side by the
# RESOLVE verb. The other closing verb is not a divergence: a `captain-held`
# close is the VERIFIED transfer to that very task, written by command_complete
# only after verifying it, so the structured row staying open behind it is the
# correct state. Neither is a still-open status decision - the OPEN DECISIONS
# fold already owns that one.
#
# Routed work is deliberately irrelevant. When the decision IS the deliverable
# there is nothing to route, so the test is only whether the status side already
# declared this task's key resolved.
# Nor does the report interpret why that resolution exists. A call can turn out
# not to be a captain arbitration at all - a premise can dissolve, or a question
# of fact can prove its first reading wrong - so the report says only that the
# two records disagree and names both reconciliation directions above.
#
# Cost stays flat on a healthy home: one `tasks-axi list`, one key scan per
# status log, and the precise per-key fold only for a key that already names a
# still-open task. If tasks-axi is unavailable or its listing cannot be parsed,
# the guard cannot read the structured record and prints nothing.
#
# Output: one `<task-id>\t<origin>\t<key>\t<title>` line per divergence, in
# status-log then key order; nothing when the two records agree.

# Every still-open task id in this home's backlog, one per line. Only the first
# two comma-separated listing fields are read - both are slugs that precede any
# quoted title - so a title containing commas or quotes cannot shift them.
open_task_ids() {
  local data
  data=$(fm_backlog_data_absolute "$DATA") || return 1
  fm_backlog_row_list "$data" 2>/dev/null | awk -F, '
    /^  [A-Za-z0-9._-]+,/ {
      id = $1
      sub(/^ +/, "", id)
      if ($2 != "done") print id
    }
  '
}

# Every key token stated anywhere in a status log. A cheap candidate scan: it
# over-includes tokens that are only prose, and status_key_closing_verb below is
# what actually decides what the stream says about a key.
status_log_key_tokens() {  # <status-file>
  grep -o '\[key=[A-Za-z0-9._-]*\]' "$1" 2>/dev/null |
    sed 's/^\[key=//; s/\]$//' | LC_ALL=C sort -u
}

list_has_line() {  # <newline-separated-list> <value>
  case $'\n'"$1"$'\n' in
    *$'\n'"$2"$'\n'*) return 0 ;;
    *) return 1 ;;
  esac
}

command_diverged() {
  local ids resolve f origin tokens id keys key show title link reported=''
  [ "$#" -eq 0 ] || { usage >&2; exit 2; }
  # Both records must belong to the SAME home or the comparison is meaningless:
  # tasks-axi reads $FM_HOME's backlog, so a state dir pointed somewhere else
  # would report one home's status logs against another home's tasks. Every
  # production caller pairs the two; a mismatch stays silent rather than
  # inventing a cross-home divergence.
  [ "$STATE" = "$FM_HOME/state" ] || return 0
  # A read-only listing on a per-wake path, so it skips the mutation-oriented
  # compatibility floor and its extra probes: a listing this parser cannot read
  # simply yields no candidates and the report stays silent.
  command -v tasks-axi >/dev/null 2>&1 || return 0
  ids=$(open_task_ids) || return 0
  [ -n "$ids" ] || return 0
  resolve=${FM_CLASSIFY_RESOLVE_VERB:-$FM_CLASSIFY_RESOLVE_VERB_DEFAULT}
  for f in "$STATE"/*.status; do
    [ -f "$f" ] && [ -r "$f" ] && [ ! -L "$f" ] || continue
    origin=$(basename "$f"); origin=${origin%.status}
    tokens=$(status_log_key_tokens "$f")
    [ -n "$tokens" ] || continue
    while IFS= read -r id; do
      [ -n "$id" ] || continue
      # The keys that could name this task in THIS log: the collapsed identity
      # (the key IS the task id) and, for a pre-collapse row, the legacy derived
      # one this origin would have minted.
      keys=$id
      case "$id" in
        "$origin-decision-"?*) keys="$keys"$'\n'"${id#"$origin-decision-"}" ;;
      esac
      while IFS= read -r key; do
        list_has_line "$tokens" "$key" || continue
        [ "$(status_key_closing_verb "$f" "$key")" = "$resolve" ] || continue
        task_show "$id" || continue
        show=$TASK_SHOW_OUTPUT
        [ "$(show_field "$show" state)" != "done" ] || continue
        captain_or_parked_hold "$(show_field_value "$show" hold_kind)" || continue
        # The title is the only free-text field here, and the report is
        # TAB-separated, so it goes through the same sanitizer every other
        # emitted field uses rather than being trusted to stay one clean line.
        title=$(sanitize_field "$(show_field_value "$show" title)")
        printf '%s\t%s\t%s\t%s\n' "$id" "$origin" "$key" "$title"
        reported="$reported$id"$'\n'
        break
      done <<INNER
$keys
INNER
    done <<EOF
$ids
EOF
  done
  # A call that recorded the key it follows (`hold --key`) is divergent once
  # that key reads resolved, whatever the key's name: the follower settles it
  # at answer time and on every drain, so one listed here is one it could not
  # settle, or one read before it ran.
  for id in $(keyed_hold_candidates 2>/dev/null); do
    list_has_line "$reported" "$id" && continue
    task_show "$id" || continue
    show=$TASK_SHOW_OUTPUT
    [ "$(show_field "$show" state)" != "done" ] || continue
    captain_or_parked_hold "$(show_field_value "$show" hold_kind)" || continue
    link=$(body_hold_key "$(decode_shown_value "$(show_field "$show" body)")")
    [ -n "$link" ] || continue
    key=${link%% *}
    origin=${link#* }
    [ "$(status_key_closing_verb "$STATE/$origin.status" "$key")" = "$resolve" ] || continue
    title=$(sanitize_field "$(show_field_value "$show" title)")
    printf '%s\t%s\t%s\t%s\n' "$id" "$origin" "$key" "$title"
  done
}

# --- a hold follows the key it was placed for --------------------------------
#
# `hold --key` records which keyed status decision or blocker a call exists
# for. That key ends the call: once the status log closes it with the resolve
# verb - an fm-send --resolve-key answer, the worker's own `resolved` line, or
# any other writer - `follow-keys` settles the hold with the resolved line as
# reconciliation evidence. A work item moves its hold to the newest other
# worker-raised `needs-decision` still open in the same log (the call the
# worker now waits on), taking that decision's words as its reason, or is
# released when none is open; a decision-only row (kind captain) closes. Only
# the resolve verb settles: a `captain-held` close is the verified transfer to
# a durable call, and a terminal `done:`/`failed:` line clears the fold without
# answering anything, so neither ends a call. A hold that recorded no key is
# never touched here. A parked call (bin/fm-parked-pile.sh) is settled as an
# active one is, except that a released key leaves it parked: carried, it stays
# parked with the new decision as its question; released, it stays parked as it
# was. docs/captain-hold-lifecycle.md owns the semantics.

# Open rows whose body records a followed key, one id per line. The listing
# only nominates rows by their escaped body text; follow_key_one re-reads each.
keyed_hold_candidates() {
  local data listing
  data=$(fm_backlog_data_absolute "$DATA") || return 1
  listing=$(fm_backlog_row_list "$data" --fields hold_kind,body 2>/dev/null) || return 1
  printf '%s\n' "$listing" | awk -F, '
    /^  [A-Za-z0-9._-]+,/ {
      row = $1
      sub(/^ +/, "", row)
      if ($2 == "done") next
      if (index($0, "Captain hold key: ")) print row
    }'
}

# The newest line in <status-file> that closes <key> with the resolve verb,
# one sanitized line of at most 500 characters.
last_resolved_line() {  # <status-file> <key>
  local line verb k last='' resolve
  resolve=${FM_CLASSIFY_RESOLVE_VERB:-$FM_CLASSIFY_RESOLVE_VERB_DEFAULT}
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in *"[key=$2]"*) ;; *) continue ;; esac
    status_line_verb "$line" verb
    [ "$verb" = "$resolve" ] || continue
    _fm_decision_key "$line" '' k || continue
    [ "$k" = "$2" ] && last=$line
  done < "$1"
  last=$(sanitize_field "$last")
  printf '%s' "${last:0:500}"
}

# The evidence a key settlement records. The settled call's hold-set stamp
# makes it unique per call, so a retry recognizes its own interrupted record
# and a later call on the same key, answered in the same words, never does.
set_key_evidence() {  # <task-id> <key> <status-task> <resolved-line> <occurrence> <hold-set>
  DECISION_TEXT="Status key resolved: $2 in $3's status log
Resolution line: $4
Captain call: $1 held since $6, occurrence $5"
  DECISION_DIGEST=$(sha256_text "$DECISION_TEXT")
}

# 0 when another open captain call already carries <key> from <status-task>:
# a row named by the key itself (the collapsed identity) or another row whose
# recorded key line names the same key in the same log.
key_followed_elsewhere() {  # <task-id> <status-task> <key>
  local id=$1 log=$2 key=$3 other
  if [ "$key" != "$id" ] && task_show "$key" \
    && [ "$(show_field "$TASK_SHOW_OUTPUT" state)" != "done" ] \
    && captain_or_parked_hold "$(show_field_value "$TASK_SHOW_OUTPUT" hold_kind)"; then
    return 0
  fi
  for other in $(keyed_hold_candidates); do
    [ "$other" != "$id" ] || continue
    task_show "$other" || continue
    captain_or_parked_hold "$(show_field_value "$TASK_SHOW_OUTPUT" hold_kind)" || continue
    [ "$(body_hold_key "$(decode_shown_value "$(show_field "$TASK_SHOW_OUTPUT" body)")")" = "$key $log" ] \
      && return 0
  done
  return 1
}

# The decision a work item's hold moves to: the newest worker-raised
# `needs-decision` still open in <status-task>'s log, other than the resolved
# key and not already carried by another call. Prints "<key>\t<note>".
carry_target() {  # <task-id> <status-task> <resolved-key>
  local id=$1 log=$2 resolved=$3 open line k verb note picked=''
  open=$(status_own_open_decisions "$STATE/$log.status")
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    k=${line%%$'\t'*}
    verb=${line#*$'\t'}; verb=${verb%%$'\t'*}
    [ "$verb" = needs-decision ] && [ "$k" != "$resolved" ] || continue
    key_followed_elsewhere "$id" "$log" "$k" && continue
    picked=$line
  done <<EOF
$open
EOF
  [ -n "$picked" ] || return 1
  k=${picked%%$'\t'*}
  note=${picked#*$'\t'}; note=${note#*$'\t'}
  ! is_blank "$note" || note="open decision $k in $log's status log"
  printf '%s\t%s' "$k" "$note"
}

follow_key_one() {  # <task-id>
  local id=$1 show state hold_kind body decoded link key log status_file line count n mode recorded_mode resume=0
  local target key2 note2 resolve policy hold_set
  validate_slug task-id "$id"
  resolve=${FM_CLASSIFY_RESOLVE_VERB:-$FM_CLASSIFY_RESOLVE_VERB_DEFAULT}
  acquire_task_control_lock "$id"
  require_tasks_axi
  task_show "$id" || return 0
  show=$TASK_SHOW_OUTPUT
  state=$(show_field "$show" state)
  [ "$state" != "done" ] || return 0
  hold_kind=$(show_field_value "$show" hold_kind)
  body=$(show_field "$show" body)
  decoded=$(decode_shown_value "$body")
  link=$(body_hold_key "$decoded")
  [ -n "$link" ] || return 0
  key=${link%% *}
  log=${link#* }
  status_file="$STATE/$log.status"
  [ "$(status_key_closing_verb "$status_file" "$key")" = "$resolve" ] || return 0
  line=$(last_resolved_line "$status_file" "$key")
  hold_set=$(body_hold_set_timestamp "$decoded")
  count=$(resolution_record_count "$body")
  recorded_mode=$(recorded_resolution_mode "$body" || true)
  case "$recorded_mode" in
    key-closed|key-released)
      set_key_evidence "$id" "$key" "$log" "$line" "$count" "$hold_set"
      [ "$(recorded_decision_digest "$body" || true)" != "$DECISION_DIGEST" ] || resume=1
      ;;
  esac
  if ! captain_or_parked_hold "$hold_kind"; then
    # Released before its body was normalized: finish that, nothing else.
    [ "$resume" = 1 ] && [ "$recorded_mode" = key-released ] || return 0
    CREW_CARD_SYNC=1
    CARD_SYNC_DETACHED=1
    normalize_resolved_body "$id"
    publish_parent_resolution_then_retire "$id" "$count" "key $key resolved"
    printf 'released: %s (key %s resolved in %s)\n' "$id" "$key" "$log"
    return 0
  fi
  CREW_CARD_SYNC=1
  CARD_SYNC_DETACHED=1
  if [ "$resume" = 1 ]; then
    n=$count
    mode=$recorded_mode
  else
    n=$((count + 1))
    mode='key-released'
    [ "$(show_field_value "$show" kind)" != captain ] || mode='key-closed'
    set_key_evidence "$id" "$key" "$log" "$line" "$n" "$hold_set"
    write_resolution_record "$id" "$mode" "$body"
  fi
  # The call this PR policy was declared for has ended either way.
  policy="$DATA/$id/hold-pr-policy.json"
  rm -f -- "$policy"
  if [ "$mode" = key-released ] && target=$(carry_target "$id" "$log" "$key"); then
    key2=${target%%$'\t'*}
    note2=${target#*$'\t'}
    publish_parent_resolution_then_retire "$id" "$n" "key $key resolved"
    tasks_axi hold "$id" --reason "$(fm_hold_reason_encode "$note2")" --kind "$hold_kind" >/dev/null \
      || fail "could not move the hold on $id to key $key2"
    publish_parent_hold "$id" $((n + 1)) needs-decision "$note2"
    task_show_or_fail "$id" "task $id disappeared while moving its hold"
    write_hold_key "$id" "$(show_field "$show" body)" "$key2" "$log" \
      "${FM_CAPTAIN_HOLD_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}" \
      || fail "could not record key $key2 on $id"
    if [ "$hold_kind" = parked ]; then
      printf 'carried: %s (key %s resolved in %s; now follows %s; it stays parked)\n' "$id" "$key" "$log" "$key2"
    else
      printf 'carried: %s (key %s resolved in %s; now follows %s)\n' "$id" "$key" "$log" "$key2"
    fi
    return 0
  fi
  if [ "$mode" = key-closed ]; then
    close_answered "$id" 0 || fail "could not close captain-held task $id after its key resolved"
  elif [ "$hold_kind" != parked ]; then
    tasks_axi unhold "$id" >/dev/null || fail "could not release captain-held task $id after its key resolved"
  fi
  normalize_resolved_body "$id"
  publish_parent_resolution_then_retire "$id" "$n" "key $key resolved"
  if [ "$mode" = key-released ] && [ "$hold_kind" = parked ]; then
    printf 'settled: %s (key %s resolved in %s; it stays parked)\n' "$id" "$key" "$log"
  else
    printf '%s: %s (key %s resolved in %s)\n' "${mode#key-}" "$id" "$key" "$log"
  fi
}

# With no argument, settle every keyed hold whose key is resolved, each in its
# own process so one failure never stops the rest; with a task id, that one;
# with --on, only the holds whose recorded key line names one of <key>s in
# <status-task>'s log.
command_follow_keys() {
  local ids id data source=0 failed=0 on='' keys='' link
  if [ "${1:-}" = --on ]; then
    [ "$#" -ge 3 ] || { usage >&2; exit 2; }
    on=$2
    shift 2
    validate_slug status-task "$on"
    for id in "$@"; do
      validate_slug key "$id"
      keys="$keys$id"$'\n'
    done
    set --
  fi
  [ "$#" -le 1 ] || { usage >&2; exit 2; }
  # The same one-home pairing `diverged` keeps: a key's status log and the held
  # task must belong to one home, so a state directory paired with another
  # home's backlog follows nothing rather than settling across homes.
  [ "$STATE" = "$FM_HOME/state" ] || return 0
  if [ "$#" -eq 1 ]; then
    follow_key_one "$1"
    return
  fi
  command -v tasks-axi >/dev/null 2>&1 || return 0
  # A home with no backlog records no captain calls, so it has none to follow;
  # a backlog that exists but cannot be read is a failure.
  [ -d "$DATA" ] || [ -L "$DATA" ] || return 0
  data=$(fm_backlog_data_absolute "$DATA") || fail "data directory cannot be resolved: $DATA"
  fm_backlog_source_present "$data" "$DATA" || source=$?
  [ "$source" -ne 1 ] || return 0
  [ "$source" -eq 0 ] || fail "${FM_BACKLOG_TRANSITION_ERROR:-the backlog cannot be read}"
  ids=$(keyed_hold_candidates) || fail "could not list the captain holds that follow a key"
  for id in $ids; do
    if [ -n "$on" ]; then
      task_show "$id" || continue
      link=$(body_hold_key "$(decode_shown_value "$(show_field "$TASK_SHOW_OUTPUT" body)")")
      [ "${link#* }" = "$on" ] || continue
      list_has_line "$keys" "${link%% *}" || continue
    fi
    "$0" follow-keys "$id" </dev/null || failed=$((failed + 1))
  done
  [ "$failed" -eq 0 ]
}

# Still an open captain call? Exit 0 yes, 1 no, 2 cannot tell (see the header).
# A row this home does not carry is 3 when the caller requests the distinction,
# and so is a home with no backlog file at all, because a backlog that does not
# exist holds nothing. Every read failure over a record that DOES exist is a 2,
# printed to stderr, because a mechanical closer must never read "cannot tell"
# as permission to close.
command_open() {  # <task-id> [--include-origin] [--identity] [--distinguish-absent]
  local id='' identity=0 distinguish_absent=0 include_origin=0 data state root file backend
  local own=absent calls='' held_for call tokens=''
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --identity) identity=1 ;;
      --distinguish-absent) distinguish_absent=1 ;;
      --include-origin) include_origin=1 ;;
      -*) usage >&2; exit 2 ;;
      *)
        [ -z "$id" ] || { usage >&2; exit 2; }
        id=$1
        ;;
    esac
    shift
  done
  case "$id" in
    ''|*[!A-Za-z0-9._-]*)
      printf 'fm-captain-hold: task id must be a non-empty privacy-safe slug: %s\n' "$id" >&2
      exit 2
      ;;
  esac
  data=$(fm_backlog_data_absolute "$DATA") \
    || { printf 'fm-captain-hold: data directory cannot be resolved: %s\n' "$DATA" >&2; exit 2; }
  root=$(fm_backlog_root "$data") \
    || { printf 'fm-captain-hold: %s\n' "$FM_BACKLOG_TRANSITION_ERROR" >&2; exit 2; }
  if ! backend=$(fm_tasks_axi_backend_resolve "$root"); then
    exit 2
  fi
  if [ "$backend" = markdown ]; then
    file=$(fm_backlog_file "$data") \
      || { printf 'fm-captain-hold: %s\n' "$FM_BACKLOG_TRANSITION_ERROR" >&2; exit 2; }
    if [ ! -e "$file" ] && [ ! -L "$file" ]; then
      # No backlog file at all: this home records no captain calls, so the task
      # is absent from it rather than held. A record that EXISTS but cannot be
      # read is a different state and still leaves by the exit 2 paths below,
      # because that one may hide a live hold.
      [ "$distinguish_absent" = 0 ] || return 3
      return 1
    fi
  fi
  fm_tasks_axi_compatible || { printf 'fm-captain-hold: compatible tasks-axi is required\n' >&2; exit 2; }
  if fm_backlog_row_probe "$data" "$id"; then
    own=found
    state=${FM_BACKLOG_ROW_STATE%% *}
    if [ "$state" != "done" ] && [ "$FM_BACKLOG_ROW_HOLD_KIND" = captain ]; then
      calls=$id
    fi
  elif [ "$FM_BACKLOG_ROW_RESULT" != not_found ]; then
    printf 'fm-captain-hold: %s\n' "$FM_BACKLOG_ROW_ERROR" >&2
    exit 2
  fi
  if [ "$include_origin" -eq 1 ]; then
    held_for=$(open_calls_held_for "$data" "$id" "$own") || {
      printf 'fm-captain-hold: the captain calls held for %s could not be listed\n' "$id" >&2
      exit 2
    }
    calls=$(printf '%s\n%s\n' "$calls" "$held_for" | awk 'NF' | LC_ALL=C sort -u)
  fi
  if [ -z "$calls" ]; then
    [ "$own" = found ] || [ "$distinguish_absent" = 0 ] || return 3
    return 1
  fi
  if [ "$identity" -eq 1 ]; then
    while IFS= read -r call; do
      task_show "$call" || {
        printf 'fm-captain-hold: captain call %s is open but its record could not be read\n' "$call" >&2
        exit 2
      }
      tokens="$tokens${tokens:+ }$(call_lifecycle_token "$call" "$TASK_SHOW_OUTPUT")"
    done <<EOF
$calls
EOF
    printf '%s\n' "$tokens"
  fi
  return 0
}

# One open call's lifecycle token for `open --identity`: its task id, hold-set
# stamp, and recorded-answer count, so each held row reads distinctly and a
# re-held row reads as a new call.
call_lifecycle_token() {  # <task-id> <show-output>
  local shown_body
  shown_body=$(show_field "$2" body)
  printf '%s@%s#%s' "$1" \
    "$(body_hold_set_timestamp "$(decode_shown_value "$shown_body")")" \
    "$(resolution_record_count "$shown_body")"
}

# Every OTHER row that is an open captain call whose recorded `Captain hold
# origin:` names <task>, one id per line. The listing only nominates candidates
# by their escaped body text; each is then re-read and confirmed through the
# same fields `open` and body_hold_origin read, so a title or note that merely
# quotes an origin line cannot count. The origin is matched by the task id
# asked and, when this home carries that row, by the backend identity
# `hold --origin` recorded for it. Nonzero when the listing or a read fails.
open_calls_held_for() {  # <resolved-data-dir> <task-id> <absent|found>
  local data=$1 id=$2 own=$3 origins=$2 listing candidates candidate shown_id origin
  if [ "$own" = found ]; then
    task_show "$id" || return 1
    shown_id=$(show_field_value "$TASK_SHOW_OUTPUT" id)
    [ -z "$shown_id" ] || [ "$shown_id" = "$id" ] || origins="$origins $shown_id"
  fi
  listing=$(fm_backlog_row_list "$data" --fields hold_kind,body 2>/dev/null) || return 1
  candidates=$(printf '%s\n' "$listing" | awk -F, -v origins="$origins" '
    BEGIN { n = split(origins, want, " ") }
    /^  [A-Za-z0-9._-]+,/ {
      row = $1
      sub(/^ +/, "", row)
      if ($2 == "done") next
      for (i = 1; i <= n; i++) {
        line = "\\nCaptain hold origin: " want[i]
        if (index($0, line "\\n") || index($0, line "\"")) { print row; next }
      }
    }')
  while IFS= read -r candidate; do
    [ -n "$candidate" ] || continue
    case " $origins " in *" $candidate "*) continue ;; esac
    task_show "$candidate" || return 1
    [ "$(show_field "$TASK_SHOW_OUTPUT" state)" != "done" ] || continue
    [ "$(show_field_value "$TASK_SHOW_OUTPUT" hold_kind)" = captain ] || continue
    origin=$(body_hold_origin "$(decode_shown_value "$(show_field "$TASK_SHOW_OUTPUT" body)")")
    case " $origins " in *" $origin "*) printf '%s\n' "$candidate" ;; esac
  done <<EOF
$candidates
EOF
}

case "${1:-}" in
  hold) shift; command_hold "$@" ;;
  answer) shift; CREW_CARD_SYNC=1; command_answer "$@" ;;
  answers) shift; command_answers "$@" ;;
  reconcile-requests) shift; command_reconcile_requests "$@" ;;
  bind) shift; command_bind "$@" ;;
  unbind) shift; command_unbind "$@" ;;
  binding) shift; command_binding "$@" ;;
  complete) shift; command_complete "$@" ;;
  verify) shift; command_verify "$@" ;;
  open) shift; command_open "$@" ;;
  answered) shift; command_answered "$@" ;;
  diverged) shift; command_diverged "$@" ;;
  follow-keys) shift; command_follow_keys "$@" ;;
  reconcile) shift; command_reconcile "$@" ;;
  pr-policy) shift; command_pr_policy "$@" ;;
  settle-pr) shift; command_settle_pr "$@" ;;
  -h|--help) usage ;;
  *) usage >&2; exit 2 ;;
esac
