#!/usr/bin/env bash
# tests/fm-t3-crew-status.test.sh - a live T3 worker's crew card status is a
# projection of its captain holds, its current state, its steering inbox, and
# its turn: bin/fm-t3-crew-status.sh driven through the real
# bin/fm-captain-hold.sh, bin/fm-crew-state.sh, bin/fm-teardown.sh, and
# bin/fm-watch.sh against the fake T3 server, with real tasks-axi backlogs.
set -u

# A fleet pane already carries GIT_CONFIG core.hooksPath.
unset GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0 GIT_CONFIG_PARAMETERS

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=tests/t3-fake-lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/t3-fake-lib.sh"

command -v node >/dev/null 2>&1 || { echo "skip: node absent"; exit 0; }
command -v tasks-axi >/dev/null 2>&1 || { echo "skip: tasks-axi not found"; exit 0; }

STATUS_SCRIPT="$ROOT/bin/fm-t3-crew-status.sh"
TMP_ROOT=$(fm_test_tmproot fm-t3-crew-status)
t3_fake_start "$TMP_ROOT/server"
cleanup() {
  t3_fake_stop
  fm_test_cleanup
}
trap cleanup EXIT

THREAD='mcp:2c8f0d4e-7b1a-4f3c-9e2d-abcdef012345'
TITLE='Print view for one recipe'
WAITING='Waiting for captain'
TESTING='Testing'

# make_home <name> -> sets HOME_DIR and a fresh fake T3 world with one thread
# titled $TITLE, for a home holding the credential and an open backlog row `w1`.
make_home() {
  local fakebin
  HOME_DIR="$TMP_ROOT/$1"
  mkdir -p "$HOME_DIR/data" "$HOME_DIR/state" "$HOME_DIR/config"
  fm_test_tasks_toml "$HOME_DIR/.tasks.toml"
  printf '## In flight\n\n## Queued\n\n## Done\n' > "$HOME_DIR/data/backlog.md"
  fakebin=$(fm_fakebin "$HOME_DIR")
  fm_fake_exit0 "$fakebin" tmux treehouse no-mistakes gh gh-axi
  t3_fake_case "$HOME_DIR/world"
  FM_T3_TITLE=$TITLE t3_fake_set 'w.statusLabels = true; w.threads = { "mcp:2c8f0d4e-7b1a-4f3c-9e2d-abcdef012345": { threadId: "mcp:2c8f0d4e-7b1a-4f3c-9e2d-abcdef012345", projectId: "proj-1",
    title: process.env.FM_T3_TITLE, status: "completed", activeRunId: null, archived: false, items: [], runs: [] } };'
  t3_fake_credential "$HOME_DIR/config/t3code-token"
  (cd "$HOME_DIR" && tasks-axi add w1 "$TITLE" --repo sample) >/dev/null \
    || fail "could not seed the backlog row"
  worker_meta w1
}

worker_meta() {  # <id> [kind] [backend] [extra-meta...]
  local id=$1 kind=${2:-ship} backend=${3:-t3code}
  shift
  [ "$#" = 0 ] || shift
  [ "$#" = 0 ] || shift
  [ -d "$HOME_DIR/copy" ] || git init -q "$HOME_DIR/copy"
  fm_write_meta "$HOME_DIR/state/$id.meta" "window=$id" "endpoint_task_id=$id" "kind=$kind" \
    "harness=claude" "backend=$backend" "t3_thread_id=$THREAD" "t3_project_id=proj-1" "worktree=$HOME_DIR/copy" "$@"
}

# second_worker <id> <thread> [kind] -> another live T3 worker on its own thread.
second_worker() {
  FM_T3_ID=$2 t3_fake_set 'w.threads[process.env.FM_T3_ID] = { threadId: process.env.FM_T3_ID, projectId: "proj-1",
    title: "other", status: "completed", activeRunId: null, archived: false, items: [], runs: [] };'
  fm_write_meta "$HOME_DIR/state/$1.meta" "window=$1" "endpoint_task_id=$1" "kind=${3:-ship}" \
    "harness=claude" "backend=t3code" "t3_thread_id=$2" "t3_project_id=proj-1" "worktree=$HOME_DIR/copy"
}

# in_a_run [kind] -> a worker with its own branch and a no-mistakes that reports
# whatever run_is writes; `no-mistakes axi status` answers nothing until then.
in_a_run() {  # [kind]
  local fb="$HOME_DIR/fakebin" wt="$HOME_DIR/copy"
  git -C "$wt" commit -q --allow-empty -m init
  git -C "$wt" checkout -q -b fm/w1
  worker_meta w1 "${1:-ship}"
  cat > "$fb/no-mistakes" <<SH
#!/usr/bin/env bash
case "\${1:-}:\${2:-}" in
  axi:) if [ -e "$HOME_DIR/run-overview" ]; then cat "$HOME_DIR/run-overview"; else cat "$HOME_DIR/run" 2>/dev/null; fi ;;
  axi:status) cat "$HOME_DIR/run" 2>/dev/null ;;
esac
exit 0
SH
  chmod +x "$fb/no-mistakes"
}

run_is() {  # <running|parked|unreadable|ended>
  local head
  head=$(git -C "$HOME_DIR/copy" rev-parse HEAD)
  rm -f "$HOME_DIR/run" "$HOME_DIR/run-overview"
  case "$1" in
    running|unreadable)
      printf 'run:\n  id: "01RUN"\n  branch: fm/w1\n  status: running\n  head: "%s"\n  pr: ""\n  findings: none\n' "$head" > "$HOME_DIR/run"
      [ "$1" = running ] || : > "$HOME_DIR/run-overview"
      ;;
    parked)
      printf 'run:\n  id: "01RUN"\n  branch: fm/w1\n  status: awaiting_approval\n  awaiting_agent: parked 2m10s\n  head: "%s"\n  pr: ""\n  findings: none\ngate: review\n' "$head" > "$HOME_DIR/run"
      ;;
  esac
}

home_env() {
  env PATH="$HOME_DIR/fakebin:$PATH" FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$HOME_DIR/state" \
    FM_PROCEVENT_CLAIM_ROOT="$HOME_DIR/claims" \
    FM_DATA_OVERRIDE="$HOME_DIR/data" FM_CONFIG_OVERRIDE="$HOME_DIR/config" "$@"
}

captain() {  # <hold-args...>
  home_env "$ROOT/bin/fm-captain-hold.sh" "$@"
}

cards() {  # <status-args...>
  home_env "$STATUS_SCRIPT" "$@"
}

answer() {  # <task-id> [--release]
  local id=$1
  shift
  printf 'go ahead\n' > "$HOME_DIR/decision"
  captain answer "$id" --decision-file "$HOME_DIR/decision" "$@" >/dev/null 2>&1
}

thread_field() {  # <title|statusLabel|statusLabelSince> [thread]
  node -e '
const w = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
process.stdout.write(w.threads[process.argv[2]][process.argv[3]] ?? "");
' "$T3_FAKE_WORLD" "${2:-$THREAD}" "$1"
}

card_of() {  # [thread]
  thread_field statusLabel "${1:-$THREAD}"
}

updates() {
  t3_fake_calls t3_thread_update | wc -l | tr -d ' '
}

turn_is() {  # <running|waiting|settled|failed>
  FM_T3_ID=$THREAD FM_T3_TURN=$1 t3_fake_set '
const t = w.threads[process.env.FM_T3_ID];
const turn = process.env.FM_T3_TURN;
t.status = turn === "settled" ? "completed" : turn;
t.activeRunId = turn === "running" ? "run-1" : null;
t.runs = [{ runId: "run-1", ordinal: 1, status: t.status }];'
}

declares() {  # <status-line> -> w1's status log holds exactly that line
  printf '%s\n' "$1" > "$HOME_DIR/state/w1.status"
}

inbox_message() {  # -> the path of a fresh unhandled steering-inbox message for w1
  # shellcheck disable=SC2016  # expanded by the inner shell
  home_env bash -c '. "$1/bin/fm-task-inbox-lib.sh"; fm_task_inbox_write "$2" w1 "the captain replied"' _ "$ROOT" "$HOME_DIR/state"
}

await_card() {  # <label>: up to 10s
  local i=0
  while [ "$i" -lt 100 ] && [ "$(card_of)" != "$1" ]; do
    sleep 0.1
    i=$((i + 1))
  done
}

test_wait_shows_only_between_turns() {
  local msg
  make_home turns
  captain hold w1 --reason "pick the layout" >/dev/null || fail "hold should succeed"
  assert_equals "$WAITING" "$(card_of)" "a hold with the worker between turns shows the wait"

  turn_is running
  cards sync || fail "sync should pass"
  assert_equals "" "$(card_of)" "a worker mid-turn drops the wait so T3 shows Working"
  captain open w1 || fail "the label never touches the hold"
  turn_is settled
  cards sync || fail "sync should pass"
  assert_equals "$WAITING" "$(card_of)" "the turn ending with the hold open brings the wait back"

  msg=$(inbox_message) || fail "could not write an inbox message"
  cards sync || fail "sync should pass"
  assert_equals "" "$(card_of)" "an unhandled steering-inbox message drops the wait before T3 reports the turn"
  mkdir -p "${msg%/*}/handled" && mv "$msg" "${msg%/*}/handled/"
  cards sync || fail "sync should pass"
  assert_equals "$WAITING" "$(card_of)" "once the message is handled and the turn is over, the wait is back"

  turn_is failed
  FM_T3_ID=$THREAD t3_fake_set 'w.threads[process.env.FM_T3_ID].statusLabel = "Unchanged"'
  cards sync || fail "sync should pass"
  assert_equals "Unchanged" "$(card_of)" "a turn that cannot be read changes no card"

  turn_is settled
  answer w1 --release || fail "the release should succeed"
  assert_equals "" "$(card_of)" "the release still clears the card"
  assert_absent "$HOME_DIR/state/t3-captain-wait" "no hold index is written"
  pass "fm-t3-crew-status: the wait shows only between turns and returns when a turn ends with the hold open"
}

test_inbox_delivery_drops_the_wait_at_once() {
  local msg
  make_home delivery
  captain hold w1 --reason "pick the layout" >/dev/null || fail "hold should succeed"
  assert_equals "$WAITING" "$(card_of)" "the wait shows first"
  msg=$(inbox_message) || fail "could not write an inbox message"
  # shellcheck disable=SC2016  # expanded by the inner shell
  home_env bash -c '. "$1/bin/fm-task-inbox-lib.sh"; fm_task_inbox_ring t3code "$2" "$3" fm-w1' _ "$ROOT" "$THREAD" "$msg" \
    || fail "the doorbell should ring"
  await_card ""
  assert_equals "" "$(card_of)" "a delivered doorbell drops the wait within seconds, with no watcher running"
  captain open w1 || fail "the delivery leaves the hold open"
  mkdir -p "${msg%/*}/handled" && mv "$msg" "${msg%/*}/handled/"
  turn_is settled
  cards sync || fail "sync should pass"
  assert_equals "$WAITING" "$(card_of)" "the wait returns from the hold alone once the message is handled and the turn ends"
  pass "fm-task-inbox-lib: a doorbell delivered to a T3 worker drops its card's wait at once"
}

test_concurrent_syncs_end_on_the_latest_read() {
  local pids='' i
  make_home concurrent
  captain hold w1 --reason "pick the layout" >/dev/null || fail "hold should succeed"
  turn_is running
  for i in 1 2 3 4; do
    cards sync >/dev/null 2>&1 &
    pids="$pids $!"
  done
  # shellcheck disable=SC2086  # one pid per word
  wait $pids
  assert_equals "" "$(card_of)" "racing passes all read the worker mid-turn"
  assert_absent "$HOME_DIR/state/.t3-crew-status.lock" "the last pass lets go of the lock"
  assert_absent "$HOME_DIR/state/.t3-crew-status.again" "no pass is left owed"
  ln -s 999999 "$HOME_DIR/state/.t3-crew-status.lock"
  turn_is settled
  cards sync || fail "a lock left by a killed pass is taken over"
  assert_equals "$WAITING" "$(card_of)" "the pass after a killed one still runs"
  pass "fm-t3-crew-status: passes run one at a time, and a killed pass's lock is taken over"
}

test_hold_labels_and_release_clears() {
  make_home own-row
  captain hold w1 --reason "pick the layout" >/dev/null || fail "hold should succeed"
  assert_equals "$WAITING" "$(card_of)" "a hold on the worker's own task labels its card"
  assert_equals "$TITLE" "$(thread_field title)" "the title stays plain"
  answer w1 --release || fail "the release should succeed"
  assert_equals "" "$(card_of)" "releasing the hold clears the card"
  assert_equals "$TITLE" "$(thread_field title)" "the title is never touched"
  assert_equals 0 "$(t3_fake_calls t3_thread_update | grep -c '"action":"rename"')" "nothing renames the thread"
  pass "fm-t3-crew-status: a hold on the worker's task labels the card, and the release clears it"
}

test_answer_and_repeat_hold_are_clean() {
  make_home closing-answer
  captain hold w1 --reason "pick the layout" >/dev/null || fail "hold should succeed"
  captain hold w1 --reason "pick the layout, still" >/dev/null || fail "a repeated hold should succeed"
  assert_equals "$WAITING" "$(card_of)" "a repeated hold keeps the label"
  assert_equals 1 "$(updates)" "a repeated hold updates nothing"
  answer w1 || fail "the closing answer should succeed"
  assert_equals "" "$(card_of)" "a closing answer clears the card"
  pass "fm-t3-crew-status: a repeated hold changes nothing, and a closing answer clears"
}

test_status_decision_alone_is_no_captain_wait() {
  make_home status-only
  declares 'needs-decision [key=layout] [at=1700000000]: which layout'
  cards sync || fail "sync should pass"
  assert_equals "Queued" "$(card_of)" "a worker's own needs-decision line is firstmate's move"
  captain hold w1 --reason "which layout" >/dev/null || fail "hold should succeed"
  assert_equals "$WAITING" "$(card_of)" "only firstmate holding the question makes it the captain's"
  pass "fm-t3-crew-status: a needs-decision line alone is not a captain wait"
}

test_origin_holds_label_until_the_last_ends() {
  local origin
  make_home origin
  worker_meta w1 scout
  captain hold w1-layout --title "Which layout" --reason "pick one" --origin w1 --repo sample >/dev/null \
    || fail "an origin hold should succeed"
  assert_equals "$WAITING" "$(card_of)" "a hold whose origin is the worker labels that worker"
  origin=$(home_env "$ROOT/bin/fm-fleet-snapshot.sh" --contribution-input \
    | jq -r '.backlog.records[] | select(.id == "w1-layout") | .hold_origin')
  assert_equals w1 "$origin" "the snapshot carries the hold's origin as a field"
  captain hold w1-colour --title "Which colour" --reason "pick one" --origin w1 --repo sample >/dev/null \
    || fail "a second origin hold should succeed"
  answer w1-layout || fail "the first answer should succeed"
  assert_equals "$WAITING" "$(card_of)" "the label stays while another hold on the worker is open"
  answer w1-colour || fail "the second answer should succeed"
  assert_equals "" "$(card_of)" "the last hold ending clears the card"
  pass "fm-t3-crew-status: a question held with --origin labels the worker until its last hold ends"
}

test_failed_label_converges_on_the_next_sync() {
  make_home failed-label
  t3_fake_set 'w.failTools = { t3_thread_update: { code: "orchestration_error", message: "no" } }'
  captain hold w1 --reason "pick the layout" >/dev/null 2>"$HOME_DIR/err" || fail "a failed label must not fail the hold"
  assert_grep "could not set the status" "$HOME_DIR/err" "a failed label is reported"
  t3_fake_set 'delete w.failTools'
  cards sync || fail "the retry should pass"
  assert_equals "$WAITING" "$(card_of)" "the next pass applies the label"

  t3_fake_set 'w.failTools = { t3_thread_update: { code: "orchestration_error", message: "no" } }'
  answer w1 --release || fail "a failed clear must not fail the release"
  assert_equals "$WAITING" "$(card_of)" "the failed clear left the label"
  cards sync >/dev/null && fail "sync reports a label it could not set"
  t3_fake_set 'delete w.failTools'
  cards sync || fail "the retry should pass"
  assert_equals "" "$(card_of)" "the next pass clears the card"
  pass "fm-t3-crew-status: a failed label never fails the hold or answer, and the next pass converges"
}

test_server_down_converges_after_restart() {
  local out
  make_home restart
  captain hold w1 --reason "pick the layout" >/dev/null || fail "hold should succeed"
  t3_fake_stop
  answer w1 --release || fail "a release must not need T3"
  out=$(cards sync) && fail "a pass that cannot reach T3 reports it"
  assert_contains "$out" "T3 could not take the crew cards" "the unreachable T3 is named"
  t3_fake_restart "$TMP_ROOT/server"
  assert_equals "$WAITING" "$(card_of)" "the label is durable across the restart"
  cards sync || fail "the pass after the restart should succeed"
  assert_equals "" "$(card_of)" "the pass after the restart clears the card"
  pass "fm-t3-crew-status: a clear that met a stopped T3 lands once T3 is back"
}

test_restart_that_loses_labels_is_republished() {
  local other='mcp:9d1e2f3a-4b5c-4d6e-8f70-123456789abc'
  make_home republish
  second_worker w2 "$other" scout
  captain hold w1 --reason "pick the layout" >/dev/null || fail "hold should succeed"
  printf 'done [at=1700000000]: report ready\n' > "$HOME_DIR/state/w2.status"
  mkdir -p "$HOME_DIR/data/w2" && printf 'report\n' > "$HOME_DIR/data/w2/report.md"
  cards sync || fail "sync should pass"
  assert_equals "$WAITING" "$(card_of)" "the first worker waits on the captain"
  assert_equals "Queued" "$(card_of "$other")" "the second worker's finished work is firstmate's move"
  t3_fake_stop
  t3_fake_set 'for (const t of Object.values(w.threads)) { delete t.statusLabel; delete t.statusLabelSince; }'
  t3_fake_restart "$TMP_ROOT/server"
  cards sync || fail "the pass after the restart should succeed"
  assert_equals "$WAITING" "$(card_of)" "a label the restart lost is set again"
  assert_equals "Queued" "$(card_of "$other")" "on every card, from one pass"
  pass "fm-t3-crew-status: a T3 restart that loses labels is repaired by the next pass"
}

test_live_label_is_the_base() {
  make_home relabelled
  captain hold w1 --reason "pick the layout" >/dev/null || fail "hold should succeed"
  FM_T3_ID=$THREAD t3_fake_set 'delete w.threads[process.env.FM_T3_ID].statusLabel'
  cards sync || fail "sync should pass"
  assert_equals "$WAITING" "$(card_of)" "the label returns on a card that lost it"
  pass "fm-t3-crew-status: a sync compares against the live card"
}

test_unreadable_backlog_leaves_the_card() {
  local out
  make_home unreadable
  captain hold w1 --reason "pick the layout" >/dev/null || fail "hold should succeed"
  FM_T3_ID=$THREAD t3_fake_set 'w.threads[process.env.FM_T3_ID].statusLabel = "Unchanged"'
  : > "$T3_FAKE_LOG"
  chmod 000 "$HOME_DIR/data/backlog.md"
  out=$(cards sync) && fail "a pass that cannot read the holds reports it"
  chmod 644 "$HOME_DIR/data/backlog.md"
  assert_contains "$out" "the backlog could not be read" "the unreadable backlog is named"
  assert_equals "Unchanged" "$(card_of)" "holds that cannot be read change no card"
  assert_equals "" "$(t3_fake_mutations)" "and change nothing in T3"
  pass "fm-t3-crew-status: holds that cannot be read leave every card alone"
}

test_gone_thread_or_worker_is_no_failure() {
  make_home gone
  captain hold w1 --reason "pick the layout" >/dev/null || fail "hold should succeed"
  FM_T3_ID=$THREAD t3_fake_set 'w.threads[process.env.FM_T3_ID].archived = true'
  cards sync || fail "an archived thread is no failure"
  assert_equals "" "$(card_of)" "an archived thread loses the label"
  FM_T3_ID=$THREAD t3_fake_set 'delete w.threads[process.env.FM_T3_ID]'
  cards sync || fail "a deleted thread is no failure"
  : > "$T3_FAKE_LOG"
  rm -f "$HOME_DIR/state/w1.meta"
  cards sync || fail "a worker with no record is no failure"
  assert_equals "" "$(t3_fake_calls t3_thread_read)" "a hold with no running worker has no card to read"
  captain open w1 || fail "the hold stays open"
  pass "fm-t3-crew-status: a gone thread or worker is no failure and leaves the hold alone"
}

test_only_t3_workers_are_labelled() {
  make_home other-backend
  worker_meta w1 ship tmux
  : > "$T3_FAKE_LOG"
  captain hold w1 --reason "pick the layout" >/dev/null || fail "hold should succeed"
  # No thread of a worker on another backend is read or changed.
  assert_equals "" "$(t3_fake_calls t3_thread_read)$(t3_fake_mutations)" "another backend makes no T3 thread call"
  make_home secondmate
  worker_meta w1 secondmate
  : > "$T3_FAKE_LOG"
  captain hold w1 --reason "pick the layout" >/dev/null || fail "hold should succeed"
  assert_equals "" "$(t3_fake_calls t3_thread_read)" "a secondmate's thread is no task card"
  make_home no-token
  rm -f "$HOME_DIR/config/t3code-token"
  cards sync || fail "a home without T3 has nothing to do"
  captain hold w1 --reason "pick the layout" >/dev/null || fail "hold should succeed"
  assert_equals "" "$(card_of)" "a home without T3 labels nothing"
  pass "fm-t3-crew-status: only a recorded T3 ship or scout is labelled"
}

test_clear_takes_the_label_off_while_the_hold_stays() {
  make_home clear
  captain hold w1 --reason "pick the layout" >/dev/null || fail "hold should succeed"
  t3_fake_set 'w.failTools = { t3_thread_update: { code: "orchestration_error", message: "no" } }'
  cards clear w1 >/dev/null && fail "clear reports a label it could not take off"
  t3_fake_set 'delete w.failTools'
  cards clear w1 || fail "clear should pass"
  assert_equals "" "$(card_of)" "clear takes the label off with the hold still open"
  captain open w1 || fail "clear must leave the captain's hold open"
  cards clear w9 || fail "clearing a task with no T3 card is no failure"
  pass "fm-t3-crew-status: clear takes the label off and leaves the hold open"
}

# teardown_home <name> -> a finished scout with an open hold, ready for cleanup.
teardown_home() {
  local proj wt fb
  make_home "$1"
  proj="$HOME_DIR/project"; wt="$HOME_DIR/wt"
  fm_git_worktree "$proj" "$wt" "fm/w1"
  fm_write_meta "$HOME_DIR/state/w1.meta" "window=fm-w1" "endpoint_task_id=w1" "worktree=$wt" "project=$proj" \
    "harness=claude" "kind=scout" "mode=no-mistakes" "yolo=off" "backend=t3code" "t3_thread_id=$THREAD" \
    "t3_project_id=proj-1" "decisions_reviewed=1" "decision_keys=" "spawn_gen=fixture-w1"
  mkdir -p "$HOME_DIR/data/w1"
  printf 'report\n' > "$HOME_DIR/data/w1/report.md"
  touch "$HOME_DIR/state/.last-watcher-beat"
  fb="$HOME_DIR/fakebin"
  cat > "$fb/treehouse" <<SH
#!/usr/bin/env bash
[ "\${1:-}" != get ] || printf '%s\n' "$wt"
exit 0
SH
  chmod +x "$fb/treehouse"
}

test_teardown_clears_before_it_archives() {
  local out rc
  teardown_home teardown
  captain hold w1 --reason "pick the layout" >/dev/null || fail "hold should succeed"
  assert_equals "$WAITING" "$(card_of)" "the scout waits on the captain before cleanup"
  : > "$T3_FAKE_LOG"
  out=$(home_env FM_ROOT_OVERRIDE="$ROOT" "$ROOT/bin/fm-teardown.sh" w1 2>&1)
  rc=$?
  expect_code 0 "$rc" "teardown should succeed: $out"
  assert_equals "t3_thread_update t3_thread_organize" "$(t3_fake_mutations)" "the label comes off before the thread is archived"
  assert_equals "" "$(card_of)" "the archived thread keeps no label"
  assert_equals "$TITLE" "$(thread_field title)" "the archived thread keeps its own title"
  : > "$T3_FAKE_LOG"
  cards sync || fail "a pass after cleanup should pass"
  assert_equals "" "$(t3_fake_calls t3_thread_read)" "a torn-down worker's card is never visited again"
  pass "fm-teardown.sh: clears the label before it archives a worker with an open captain wait"
}

test_testing_follows_the_run() {
  local since
  make_home testing
  in_a_run
  cards sync || fail "a pass with no run should pass"
  assert_equals 0 "$(updates)" "a worker with no run costs no update"

  run_is running
  cards sync || fail "the pass should pass"
  assert_equals "$TESTING" "$(card_of)" "an active run shows Testing"
  assert_equals "$TITLE" "$(thread_field title)" "Testing leaves the title plain"
  since=$(thread_field statusLabelSince)
  [ -n "$since" ] || fail "T3 stamps when Testing started"

  run_is parked
  sleep 1
  cards sync || fail "the pass should pass"
  assert_equals "$TESTING" "$(card_of)" "a run parked at a gate is still active"
  assert_equals 1 "$(updates)" "a repeat updates nothing"
  assert_equals "$since" "$(thread_field statusLabelSince)" "Testing keeps its start time"
  turn_is running
  cards sync || fail "the pass should pass"
  assert_equals "$TESTING" "$(card_of)" "Testing shows while the worker works too"
  assert_equals "$since" "$(thread_field statusLabelSince)" "and keeps its start time through the turn"
  turn_is settled

  run_is unreadable
  home_env "$ROOT/bin/fm-crew-state.sh" w1 > "$HOME_DIR/crew-state"
  assert_grep "state: unknown · source: run-step" "$HOME_DIR/crew-state" "this case must be a run that cannot be read"
  FM_T3_ID=$THREAD t3_fake_set 'w.threads[process.env.FM_T3_ID].statusLabel = "Unchanged"'
  cards sync || fail "the pass should pass"
  assert_equals "Unchanged" "$(card_of)" "a run that cannot be read changes no card"

  run_is ended
  cards sync || fail "the pass should pass"
  assert_equals "" "$(card_of)" "the end of the run clears the card"
  pass "fm-t3-crew-status: Testing shows while the run is active, keeps its start time, and clears when it ends"
}

test_a_pass_that_finds_another_running_is_owed() {
  local holder
  make_home runs-coalesced
  in_a_run
  run_is running
  sleep 30 &
  holder=$!
  ln -s "$holder" "$HOME_DIR/state/.t3-crew-status.lock"
  cards sync || fail "a pass that finds another running should pass"
  assert_equals "" "$(card_of)" "it leaves the work to the running pass"
  assert_present "$HOME_DIR/state/.t3-crew-status.again" "and asks it for one more pass"
  kill "$holder" 2>/dev/null
  wait "$holder" 2>/dev/null
  cards sync || fail "the next pass should pass"
  assert_equals "$TESTING" "$(card_of)" "the next pass reads the run like any other"
  assert_absent "$HOME_DIR/state/.t3-crew-status.lock" "the pass lets go of the lock"
  assert_absent "$HOME_DIR/state/.t3-crew-status.again" "and owes nothing"
  pass "fm-t3-crew-status: a pass that finds another running is owed, and the next pass reads every run"
}

test_waiting_outranks_testing() {
  local since
  make_home outranks
  in_a_run
  run_is running
  cards sync || fail "the pass should pass"
  assert_equals "$TESTING" "$(card_of)" "the run shows first"
  captain hold w1 --reason "pick the layout" >/dev/null || fail "hold should succeed"
  assert_equals "$WAITING" "$(card_of)" "a hold outranks the run at once"
  cards sync || fail "the pass should pass"
  assert_equals "$WAITING" "$(card_of)" "a later pass keeps the wait on top"
  turn_is running
  cards sync || fail "the pass should pass"
  assert_equals "$TESTING" "$(card_of)" "a worker mid-turn through the wait shows its active run"
  turn_is settled
  cards sync || fail "the pass should pass"
  assert_equals "$WAITING" "$(card_of)" "the turn's end puts the wait back on top"
  since=$(thread_field statusLabelSince)
  sleep 1
  answer w1 --release || fail "the release should succeed"
  assert_equals "$TESTING" "$(card_of)" "the end of the wait falls back to the run"
  [ "$(thread_field statusLabelSince)" != "$since" ] || fail "Testing after a wait starts its own clock"
  run_is ended
  cards sync || fail "the pass should pass"
  assert_equals "" "$(card_of)" "then the end of the run clears the card"
  pass "fm-t3-crew-status: Waiting for captain outranks Testing, and Testing returns when the wait ends"
}

test_a_scout_never_shows_testing() {
  make_home scout
  in_a_run scout
  run_is running
  cards sync || fail "the pass should pass"
  assert_equals 0 "$(updates)" "a scout's run is not read, and its card is left alone"
  pass "fm-t3-crew-status: only a ship shows Testing"
}

test_declared_states_label_between_turns() {
  make_home declared
  worker_meta w1 scout
  declares 'paused [at=1700000000]: waiting for the upstream release'
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "a pause that names no end and has no job running is firstmate's move"
  declares 'blocked [at=1700000000]: the fixture repository is missing'
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "a blocker reads Queued"
  turn_is running
  cards sync || fail "the pass should pass"
  assert_equals "" "$(card_of)" "a worker at work shows T3's own Working"
  turn_is settled
  mkdir -p "$HOME_DIR/data/w1" && printf 'report\n' > "$HOME_DIR/data/w1/report.md"
  declares 'done [at=1700000000] [switch-ons=none]: report ready'
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "finished work reads Queued"
  inbox_message >/dev/null || fail "could not write an inbox message"
  cards sync || fail "the pass should pass"
  assert_equals "" "$(card_of)" "a pending steer takes Queued off before the turn starts"
  rm -f "$HOME_DIR/state/w1.inbox/"*.msg
  declares 'failed [at=1700000000]: the reproduction does not hold'
  cards sync || fail "the pass should pass"
  assert_equals "Failed" "$(card_of)" "a failure reads Failed"
  declares 'working [at=1700000000]: reading the code'
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "a worker that said working and then stopped is firstmate's move"
  rm -f "$HOME_DIR/state/w1.status"
  cards sync || fail "the pass should pass"
  assert_equals "" "$(card_of)" "a worker that has declared nothing carries no label"
  pass "fm-t3-crew-status: Queued and Failed follow the worker's state between turns"
}

# job_runs -> a detached job of w1's that is still running, started through
# the real bin/fm-job.sh; stop_job ends it.
job_runs() {
  home_env "$ROOT/bin/fm-job.sh" start w1 --cwd "$HOME_DIR" -- sleep 300 >/dev/null || fail "could not start a job"
}

stop_job() {
  home_env "$ROOT/bin/fm-job.sh" stop w1 1 >/dev/null 2>&1 || fail "could not stop the job"
}

test_waiting_is_a_wait_that_ends_by_itself() {
  local tonight noon
  make_home own-wait
  worker_meta w1 scout
  # Noon on 1 Jan 2099, local time, so the end falls on that local day in any zone.
  noon=$(perl -e 'use POSIX; print strftime("%Y-%m-%dT%H:%MZ", gmtime(mktime(0, 0, 12, 1, 0, 199)))')
  declares "paused [at=1700000000]: the import is running until $noon"
  cards sync || fail "the pass should pass"
  assert_equals "Waiting · 1 Jan 2099" "$(card_of)" "a pause whose end time is on a later day reads Waiting with that day"
  # The last minute of today, local time, so the end is ahead and still today.
  tonight=$(perl -e 'use POSIX; my @t = localtime(time); print strftime("%Y-%m-%dT%H:%MZ", gmtime(mktime(0, 59, 23, $t[3], $t[4], $t[5])))')
  if [ "$(date +%H%M)" -lt 2358 ]; then
    declares "paused [at=1700000000]: the import is running until $tonight"
    cards sync || fail "the pass should pass"
    assert_equals "Waiting" "$(card_of)" "a pause that ends today reads Waiting with no date"
  fi
  declares 'paused [at=1700000000]: the import is running until 2000-01-01T00:00Z'
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "once its end time has passed the pause is firstmate's move"
  declares 'paused [at=1700000000]: round 1 judged'
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "a hand-over written as a pause is firstmate's move"

  job_runs
  cards sync || fail "the pass should pass"
  assert_equals "Waiting" "$(card_of)" "a running job of the worker's own reads Waiting, whatever its pause says"
  declares 'done [at=1700000000] [switch-ons=none]: report ready'
  mkdir -p "$HOME_DIR/data/w1" && printf 'report\n' > "$HOME_DIR/data/w1/report.md"
  cards sync || fail "the pass should pass"
  assert_equals "Waiting" "$(card_of)" "the job still runs, so the card still waits on it"
  captain hold w1-call --title "Call" --reason "pick the layout" --origin w1 --repo sample >/dev/null \
    || fail "a captain hold should succeed"
  assert_equals "$WAITING" "$(card_of)" "a call for the captain outranks a running job"
  answer w1-call || fail "the answer should succeed"
  stop_job
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "the job's end leaves the finished work with firstmate"
  pass "fm-t3-crew-status: Waiting shows only for a running job or a pause whose end time is ahead"
}

test_trouble_outranks_a_running_job() {
  make_home job-blocked
  worker_meta w1 scout
  job_runs
  declares 'blocked [at=1700000000]: need the staging creds'
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "a blocked worker is firstmate's move though its job still runs"
  stop_job
  make_home job-question
  worker_meta w1 scout
  job_runs
  declares 'needs-decision [key=layout] [at=1700000000]: which layout'
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "an open question is firstmate's move though the worker's job still runs"
  stop_job
  pass "fm-t3-crew-status: a blocked worker or an open question reads Queued while its own job runs"
}

# T3 reads a thread `waiting` when the worker's turn has ended while a
# background job it started still runs, and wakes the worker when that job
# ends: a wait that ends by itself, with no status line needed, under the same
# precedence as every other own wait. Only a running turn clears it.
test_a_waiting_thread_reads_waiting() {
  make_home t3-waiting
  worker_meta w1 scout
  declares 'working [at=1700000000]: driving the simulator check'
  turn_is waiting
  home_env "$ROOT/bin/fm-crew-state.sh" w1 > "$HOME_DIR/crew-state"
  assert_grep "state: working · source: pane" "$HOME_DIR/crew-state" "this case must be a thread crew-state counts busy"
  cards sync || fail "the pass should pass"
  assert_equals "Waiting" "$(card_of)" "a thread T3 holds waiting on the worker's background job reads Waiting"
  turn_is running
  cards sync || fail "the pass should pass"
  assert_equals "" "$(card_of)" "a running turn clears it so T3 shows its own Working"
  turn_is waiting
  rm -f "$HOME_DIR/state/w1.status"
  cards sync || fail "the pass should pass"
  assert_equals "Waiting" "$(card_of)" "the wait needs no status line"
  declares 'blocked [at=1700000000]: need the staging creds'
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "a blocked worker is firstmate's move though T3 holds it waiting"
  declares 'needs-decision [key=layout] [at=1700000000]: which layout'
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "an open question is firstmate's move though T3 holds it waiting"
  declares 'failed [at=1700000000]: the reproduction does not hold'
  cards sync || fail "the pass should pass"
  assert_equals "Failed" "$(card_of)" "a failure reads Failed though T3 holds it waiting"
  declares 'working [at=1700000000]: driving the simulator check'
  inbox_message >/dev/null || fail "could not write an inbox message"
  cards sync || fail "the pass should pass"
  assert_equals "" "$(card_of)" "a pending steer takes Waiting off before the turn starts"
  rm -f "$HOME_DIR/state/w1.inbox/"*.msg
  captain hold w1 --reason "pick the layout" >/dev/null || fail "hold should succeed"
  assert_equals "$WAITING" "$(card_of)" "a call for the captain outranks the wait"
  answer w1 --release || fail "the release should succeed"
  assert_equals "Waiting" "$(card_of)" "the release puts the worker's own wait back"
  turn_is settled
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "once the job's end wakes the worker and its turn settles, the card is as before"

  make_home t3-waiting-run
  in_a_run
  run_is running
  turn_is waiting
  cards sync || fail "the pass should pass"
  assert_equals "$TESTING" "$(card_of)" "an active run outranks the waiting thread"
  pass "fm-t3-crew-status: a thread T3 holds waiting reads Waiting under the usual precedence, and only a running turn clears it"
}

# The captain's move that rests on the worker's declared state, an open review
# board or a finished ship whose landing needs his word, still reads Waiting
# for captain while T3 holds the thread waiting on a background job, such as a
# worker polling its board for his feedback.
test_a_waiting_thread_keeps_the_captains_move() {
  local head
  finished_scout t3-waiting-board
  arm_board
  turn_is waiting
  cards sync || fail "the pass should pass"
  assert_equals "$WAITING" "$(card_of)" "an open board waits on the captain though T3 holds the thread waiting"

  make_home t3-waiting-landing
  git -C "$HOME_DIR/copy" symbolic-ref HEAD refs/heads/main
  git -C "$HOME_DIR/copy" commit -q --allow-empty -m init
  git -C "$HOME_DIR/copy" checkout -q -b fm/w1
  git -C "$HOME_DIR/copy" commit -q --allow-empty -m work
  head=$(git -C "$HOME_DIR/copy" rev-parse HEAD)
  worker_meta w1 ship t3code "project=$HOME_DIR/copy" mode=local-only yolo=off
  declares "done [at=1700000000] [switch-ons=none]: ready in branch fm/w1 at $head"
  turn_is waiting
  cards sync || fail "the pass should pass"
  assert_equals "$WAITING" "$(card_of)" "a finished ship needing the captain's word waits on him though T3 holds the thread waiting"
  git -C "$HOME_DIR/copy" branch -f main "$head"
  cards sync || fail "the pass should pass"
  assert_equals "Waiting" "$(card_of)" "once landed, the waiting thread is the worker's own wait"
  pass "fm-t3-crew-status: a thread T3 holds waiting never hides the captain's move"
}

# While T3 holds the thread waiting, the card follows crew-state's reading of
# the worker's declarations, not the bare verb: a ship `done:` the completion
# check refuses reads blocked, so Queued, and a claim made before a T3 restart
# the worker has not answered reads unknown, as each does with the thread idle.
test_a_waiting_thread_follows_crew_states_reading() {
  local size
  make_home t3-waiting-refused-done
  git -C "$HOME_DIR/copy" symbolic-ref HEAD refs/heads/main
  git -C "$HOME_DIR/copy" commit -q --allow-empty -m init
  worker_meta w1 ship t3code "project=$HOME_DIR/copy" mode=local-only yolo=off
  declares 'done [at=1700000000] [switch-ons=none]: ready in branch fm/w1 at 0123456789abcdef0123456789abcdef01234567'
  home_env "$ROOT/bin/fm-crew-state.sh" w1 > "$HOME_DIR/crew-state"
  assert_grep "state: blocked · source: status-log" "$HOME_DIR/crew-state" "this case must be a done the completion check refuses"
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "a refused done is firstmate's move with the thread idle"
  turn_is waiting
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "a refused done never asks the captain to land it while T3 holds the thread waiting"

  finished_scout t3-waiting-restart
  arm_board
  declares 'working [at=1700000000]: polling the board'
  size=$(wc -c < "$HOME_DIR/state/w1.status" | tr -d ' ')
  printf 'server=2026-01-01T00:00:00.000Z\noffset=%s\ndoorbell=sent\n' "$size" > "$HOME_DIR/state/w1.t3-restart"
  home_env "$ROOT/bin/fm-crew-state.sh" w1 > "$HOME_DIR/crew-state"
  assert_grep "state: unknown · source: status-log" "$HOME_DIR/crew-state" "this case must be a claim from before an unanswered restart"
  turn_is waiting
  cards sync || fail "the pass should pass"
  assert_equals "Waiting" "$(card_of)" "an unanswered restart's working claim is no captain's move, only the thread's own wait"
  printf 'working [at=1700000100]: back on the board after the restart\n' >> "$HOME_DIR/state/w1.status"
  cards sync || fail "the pass should pass"
  assert_equals "$WAITING" "$(card_of)" "once the worker answers the restart, its open board waits on the captain again"
  pass "fm-t3-crew-status: a thread T3 holds waiting reads at crew-state's reading of the worker's declarations"
}

# A sync request that arrives mid-pass runs a second pass in the same process;
# that pass reads every worker afresh. Here a fake jq starts w1's no-mistakes
# run and asks for one more pass just as the first pass stages its cards, so
# the second pass's first reading comes from the run, not the pane.
test_a_repeat_pass_reads_a_waiting_thread_afresh() {
  local real_jq
  make_home t3-repeat-pass
  in_a_run
  declares 'working [at=1700000000]: polling the board'
  turn_is waiting
  real_jq=$(command -v jq)
  cat > "$HOME_DIR/fakebin/jq" <<SH
#!/usr/bin/env bash
case "\$*" in
  *'{cards: .}'*)
    if [ -e "$HOME_DIR/flip" ]; then
      rm -f "$HOME_DIR/flip"
      head=\$(git -C "$HOME_DIR/copy" rev-parse HEAD)
      printf 'run:\n  id: "01RUN"\n  branch: fm/w1\n  status: running\n  head: "%s"\n  pr: ""\n  findings: none\n' "\$head" > "$HOME_DIR/run"
      : > "$HOME_DIR/state/.t3-crew-status.again"
    fi
    ;;
esac
exec "$real_jq" "\$@"
SH
  chmod +x "$HOME_DIR/fakebin/jq"
  cards sync || fail "the pass should pass"
  assert_equals "Waiting" "$(card_of)" "a working claim on a waiting thread reads as the thread's own wait"
  : > "$HOME_DIR/flip"
  cards sync || fail "the passes should pass"
  [ ! -e "$HOME_DIR/flip" ] || fail "the first pass never staged its cards"
  assert_equals "$TESTING" "$(card_of)" "the repeat pass kept the first pass's reading of a waiting thread"
  pass "fm-t3-crew-status: a repeat pass in one process reads a waiting thread afresh"
}

# A worker's own `paused [wait=job]` line (bin/fm-brief.sh tells a worker to
# write it before ending a turn with a background shell or monitor running)
# is a wait that ends by itself, the same reading bin/fm-park.sh makes, until
# a T3 server restart ends the session and the worker has not answered.
test_a_job_wait_pause_reads_waiting() {
  local size
  make_home job-wait-pause
  worker_meta w1 scout
  declares 'paused [wait=job] [at=1700000000]: watching the build monitor'
  cards sync || fail "the pass should pass"
  assert_equals "Waiting" "$(card_of)" "a worker waiting on its own background job read as firstmate's move"
  size=$(wc -c < "$HOME_DIR/state/w1.status" | tr -d ' ')
  printf 'offset=%s\n' "$size" > "$HOME_DIR/state/w1.t3-restart"
  cards sync || fail "the pass should pass"
  [ "$(card_of)" != Waiting ] || fail "a job wait a T3 server restart voided still read as the worker's own wait"
  rm -f "$HOME_DIR/state/w1.t3-restart"
  declares 'paused [at=1700000000]: thinking it over'
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "a plain pause with no until time and no job read as a wait"
  pass "fm-t3-crew-status: a worker's own job-wait pause reads Waiting, unless a T3 restart voided it, and a plain pause reads Queued"
}

# hold_kind <id> <parked|future> -> an open hold of that kind on the row.
hold_kind() {
  (cd "$HOME_DIR" && tasks-axi hold "$1" --reason "held for the test" --kind "$2") >/dev/null \
    || fail "could not hold $1 as $2"
}

test_decision_key_alone_is_firstmates_move() {
  make_home board-review
  worker_meta w1 scout
  declares 'needs-decision [key=board-review] [at=1700000000]: pick a layout on the board'
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "a review question with no listening board is firstmate's to put to the captain"
  hold_kind w1 parked
  cards sync || fail "the pass should pass"
  assert_equals "Parked" "$(card_of)" "the captain's park sets it aside"
  pass "fm-t3-crew-status: a worker's question key alone never makes it the captain's move"
}

# arm_board [task] -> a real task-owned Lavish registration, with no listener.
arm_board() {
  local id=${1:-w1} meta="$HOME_DIR/state/${1:-w1}.meta"
  sed "s/^window=.*/window=fm-$id/" "$meta" > "$meta.new" && mv "$meta.new" "$meta"
  printf 'project=%s\n' "$HOME_DIR/copy" >> "$meta"
  home_env "$ROOT/bin/fm-procevent.sh" register-task lavish lavish-board "$id" -- /bin/true >/dev/null \
    || fail "could not register the board"
}

retire_board() {
  home_env "$ROOT/bin/fm-procevent.sh" retire lavish-board >/dev/null || fail "could not retire the board"
}

# board_round <body> -> capture one round for w1's board and print its file.
board_round() {
  printf '%s\n' "$1" > "$HOME_DIR/round"
  # shellcheck disable=SC2016  # expanded by the inner shell
  home_env bash -c '. "$1/bin/fm-pr-lib.sh"; . "$1/bin/fm-wake-lib.sh"; . "$1/bin/fm-procevent-lib.sh"
    fm_procevent_capture "$2" lavish-board lavish "$3" w1' _ "$ROOT" "$HOME_DIR/state" "$HOME_DIR/round" \
    || fail "could not capture a board round"
}

finished_scout() {  # <home-name>
  make_home "$1"
  worker_meta w1 scout
  mkdir -p "$HOME_DIR/data/w1" && printf 'report\n' > "$HOME_DIR/data/w1/report.md"
  declares 'done [at=1700000000] [switch-ons=none]: report ready on the board'
}

test_open_board_is_the_captains_move() {
  finished_scout open-board
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "a finished scout with no board is firstmate's move"
  arm_board
  cards sync || fail "the pass should pass"
  assert_equals "$WAITING" "$(card_of)" "a finished scout with an armed board and no decision line waits on the captain"
  retire_board
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "a retired board stops counting"

  finished_scout open-board-other-owner
  second_worker w2 'mcp:other-board-owner' scout
  arm_board w2
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "another worker's board does not count"
  assert_equals "" "$(card_of 'mcp:other-board-owner')" "a working board owner keeps its own label"

  finished_scout open-board-rounds
  arm_board
  board_round $'session:\n  status: feedback' >/dev/null
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "an unacknowledged captain round is the worker's move"
  home_env "$ROOT/bin/fm-procevent.sh" handled lavish-board 1 >/dev/null || fail "the owner should acknowledge the round"
  cards sync || fail "the pass should pass"
  assert_equals "$WAITING" "$(card_of)" "an acknowledged round leaves the board waiting on the captain again"

  finished_scout open-board-ended
  arm_board
  board_round $'session:\n  status: ended\n  ended_by: user' >/dev/null
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "a session the captain ended is the worker's to conclude"
  home_env "$ROOT/bin/fm-procevent.sh" handled lavish-board 1 >/dev/null || fail "the owner should conclude the board"
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "a concluded board stops counting"

  finished_scout open-board-unreadable
  arm_board
  chmod 000 "$HOME_DIR/state/procevent/lavish-board.source"
  cards sync || fail "the pass should pass"
  chmod 600 "$HOME_DIR/state/procevent/lavish-board.source"
  assert_equals "Queued" "$(card_of)" "an unreadable record leaves the label the other rules give"
  pass "fm-t3-crew-status: an armed board waits on the captain until it is answered or retired"
}

test_open_board_precedence() {
  local bedtime='☾︎ Scheduled'
  finished_scout board-in-pile
  arm_board
  hold_kind w1 parked
  cards sync || fail "the pass should pass"
  assert_equals "Parked" "$(card_of)" "a parked board reads Parked"

  finished_scout board-dated
  arm_board
  captain hold w1 --reason "look after the trip" --until 2099-01-01 >/dev/null || fail "a dated hold should succeed"
  cards sync || fail "the pass should pass"
  assert_equals "Scheduled · 1 Jan 2099" "$(card_of)" "a board with a call put off to a date reads Scheduled with its date"

  finished_scout board-bedtime
  arm_board
  future_hold w1 "At bedtime: run the move"
  cards sync || fail "the pass should pass"
  assert_equals "$bedtime" "$(card_of)" "bedtime work with a board keeps its moon"

  finished_scout board-future
  arm_board
  future_hold w1 "After the release: run the move"
  cards sync || fail "the pass should pass"
  assert_equals "Scheduled" "$(card_of)" "a future hold outranks the board"

  finished_scout board-blocked
  arm_board
  declares 'blocked [at=1700000000]: the fixture repository is missing'
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "a blocked worker keeps its label"
  declares 'failed [at=1700000000]: the reproduction does not hold'
  cards sync || fail "the pass should pass"
  assert_equals "Failed" "$(card_of)" "a failed worker keeps its label"

  for state in paused parked; do
    make_home "board-$state"
    worker_meta w1 scout
    arm_board
    if [ "$state" = paused ]; then
      declares 'paused [at=1700000000]: waiting for the go'
    else
      declares 'needs-decision [key=layout] [at=1700000000]: pick one'
    fi
    cards sync || fail "the pass should pass"
    assert_equals "$WAITING" "$(card_of)" "a $state worker with an armed board waits on the captain"
  done

  finished_scout board-working
  arm_board
  turn_is running
  cards sync || fail "the pass should pass"
  assert_equals "" "$(card_of)" "a working board owner shows T3's own Working"
  turn_is settled
  inbox_message >/dev/null
  cards sync || fail "the pass should pass"
  assert_equals "" "$(card_of)" "an unhandled steering message keeps T3's own Working"
  pass "fm-t3-crew-status: holds, trouble, and work outrank an open board as they should"
}

test_finished_ship_follows_its_merge_posture() {
  local head
  make_home landing
  git -C "$HOME_DIR/copy" symbolic-ref HEAD refs/heads/main
  git -C "$HOME_DIR/copy" commit -q --allow-empty -m init
  git -C "$HOME_DIR/copy" checkout -q -b fm/w1
  git -C "$HOME_DIR/copy" commit -q --allow-empty -m work
  head=$(git -C "$HOME_DIR/copy" rev-parse HEAD)
  worker_meta w1 ship t3code "project=$HOME_DIR/copy" mode=local-only yolo=off
  declares "done [at=1700000000] [switch-ons=none]: ready in branch fm/w1 at $head"
  cards sync || fail "the pass should pass"
  assert_equals "$WAITING" "$(card_of)" "a finished ship with yolo off needs the captain's approval"
  worker_meta w1 ship t3code "project=$HOME_DIR/copy" mode=local-only
  cards sync || fail "the pass should pass"
  assert_equals "$WAITING" "$(card_of)" "a finished ship with no recorded yolo needs the captain's approval"
  worker_meta w1 ship t3code "project=$HOME_DIR/copy" mode=local-only yolo=on
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "a finished ship with yolo on is firstmate's to land"
  worker_meta w1 ship t3code "project=$HOME_DIR/copy" mode=local-only yolo=off
  git -C "$HOME_DIR/copy" branch -f main "$head"
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "a landed local-only ship no longer waits for the captain"
  pass "fm-t3-crew-status: a finished ship reads by who may land it"
}

test_merged_pr_no_longer_waits_for_the_captain() {
  local head pr='https://github.com/acme/widgets/pull/7'
  make_home merged-pr
  in_a_run
  worker_meta w1 ship t3code "project=$HOME_DIR/copy" mode=no-mistakes yolo=off "pr=$pr"
  head=$(git -C "$HOME_DIR/copy" rev-parse HEAD)
  printf 'run:\n  id: "01RUN"\n  branch: fm/w1\n  status: completed\n  outcome: passed\n  head: "%s"\n  pr: "%s"\n  findings: none\n' \
    "$head" "$pr" > "$HOME_DIR/run"
  cat > "$HOME_DIR/fakebin/gh" <<SH
#!/usr/bin/env bash
cat "$HOME_DIR/pr-state"
SH
  chmod +x "$HOME_DIR/fakebin/gh"
  printf 'state=OPEN\nmerged=false\n' > "$HOME_DIR/pr-state"
  cards sync || fail "the pass should pass"
  assert_equals "$WAITING" "$(card_of)" "an open PR with yolo off waits for the captain"
  printf 'state=MERGED\nmerged=true\n' > "$HOME_DIR/pr-state"
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "a merged PR no longer waits for the captain"
  pass "fm-t3-crew-status: a ship whose PR merged has had its approval"
}

# Records a PR merged through the merge poll's own marker writer.
merge_poll_recorded() {  # <pr-url>
  bash -c '. "$1/bin/fm-pr-lib.sh"; fm_pr_url_parse "$3" && fm_pr_poll_merge_mark_notified "$2" w1 \
    "$FM_PR_PROVIDER" "$FM_PR_HOST" "$FM_PR_PATH" "$FM_PR_NUMBER"' _ "$ROOT" "$HOME_DIR/state" "$1" \
    || fail "could not record the merge"
}

test_merged_direct_pr_no_longer_waits_for_the_captain() {
  local pr='https://github.com/acme/widgets/pull/7'
  make_home merged-direct-pr
  git -C "$HOME_DIR/copy" commit -q --allow-empty -m init
  git -C "$HOME_DIR/copy" checkout -q -b fm/w1
  git -C "$HOME_DIR/copy" update-ref refs/remotes/origin/fm/w1 HEAD
  worker_meta w1 ship t3code "project=$HOME_DIR/copy" mode=direct-PR yolo=off "pr=$pr"
  declares "done [at=1700000000] [switch-ons=none]: PR $pr"
  cards sync || fail "the pass should pass"
  assert_equals "$WAITING" "$(card_of)" "an unmerged direct PR with yolo off waits for the captain"
  merge_poll_recorded 'https://github.com/acme/widgets/pull/8'
  cards sync || fail "the pass should pass"
  assert_equals "$WAITING" "$(card_of)" "another PR's merge does not land this ship"
  merge_poll_recorded "$pr"
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "a direct PR the merge poll recorded merged no longer waits"
  pass "fm-t3-crew-status: a direct-PR ship with its own PR recorded merged has had its approval"
}

# finished_unlanded_ship <home> -> a yolo-off local-only ship reporting a commit
# that is not on the default branch.
finished_unlanded_ship() {
  local head
  make_home "$1"
  git -C "$HOME_DIR/copy" symbolic-ref HEAD refs/heads/main
  git -C "$HOME_DIR/copy" commit -q --allow-empty -m init
  git -C "$HOME_DIR/copy" checkout -q -b fm/w1
  git -C "$HOME_DIR/copy" commit -q --allow-empty -m work
  head=$(git -C "$HOME_DIR/copy" rev-parse HEAD)
  worker_meta w1 ship t3code "project=$HOME_DIR/copy" mode=local-only yolo=off
  declares "done [at=1700000000] [switch-ons=none]: ready in branch fm/w1 at $head"
}

test_future_and_parked_holds() {
  make_home other-holds
  hold_kind w1 future
  cards sync || fail "the pass should pass"
  assert_equals "Scheduled" "$(card_of)" "a future hold on the worker's task reads Scheduled"
  make_home future-origin
  captain hold w1-later --title "Bedtime" --reason "after bedtime" --origin w1 --repo sample >/dev/null \
    || fail "an origin hold should succeed"
  hold_kind w1-later future
  cards sync || fail "the pass should pass"
  assert_equals "Scheduled" "$(card_of)" "a future hold raised for the worker reads Scheduled"
  make_home future-dated
  (cd "$HOME_DIR" && tasks-axi hold w1 --reason "after the pilot week" --kind future --until 2099-03-09) >/dev/null \
    || fail "could not hold w1 for a date"
  captain hold w1-later --title "Later" --reason "after the review" --origin w1 --repo sample >/dev/null \
    || fail "an origin hold should succeed"
  (cd "$HOME_DIR" && tasks-axi hold w1-later --reason "after the review" --kind future --until 2099-02-01) >/dev/null \
    || fail "could not date the origin hold"
  cards sync || fail "the pass should pass"
  assert_equals "Scheduled · 1 Feb 2099" "$(card_of)" "a dated future hold shows the earliest date that counts"
  (cd "$HOME_DIR" && tasks-axi hold w1-later --reason "after the review" --kind future --until 2000-01-01) >/dev/null \
    || fail "could not date the origin hold in the past"
  cards sync || fail "the pass should pass"
  assert_equals "Scheduled · 9 Mar 2099" "$(card_of)" "a future hold whose date has passed never names that day"
  (cd "$HOME_DIR" && tasks-axi hold w1 --reason "after the pilot week" --kind future --until 2000-02-01) >/dev/null \
    || fail "could not date the hold in the past"
  cards sync || fail "the pass should pass"
  assert_equals "Scheduled" "$(card_of)" "future holds whose dates have all passed read Scheduled with no date"
  make_home parked
  hold_kind w1 parked
  cards sync || fail "the pass should pass"
  assert_equals "Parked" "$(card_of)" "a parked worker reads Parked"
  declares 'needs-decision [key=layout] [at=1700000000]: which layout'
  cards sync || fail "the pass should pass"
  assert_equals "Parked" "$(card_of)" "a parked worker's open question stays set aside with it"
  declares 'blocked [at=1700000000]: the fixture repository is missing'
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "a parked worker that is blocked is firstmate's move"
  declares 'failed [at=1700000000]: the reproduction does not hold'
  cards sync || fail "the pass should pass"
  assert_equals "Failed" "$(card_of)" "a parked worker that failed reads Failed"
  finished_unlanded_ship parked-ship
  hold_kind w1 parked
  cards sync || fail "the pass should pass"
  assert_equals "Parked" "$(card_of)" "a finished ship the captain parked reads Parked"
  make_home failed-future
  hold_kind w1 future
  declares 'failed [at=1700000000]: the reproduction does not hold'
  cards sync || fail "the pass should pass"
  assert_equals "Failed" "$(card_of)" "a failed worker with a future hold reads Failed"
  make_home failed-dated
  captain hold w1 --reason "pick the layout" --until 2099-01-01 >/dev/null || fail "a dated hold should succeed"
  declares 'failed [at=1700000000]: the reproduction does not hold'
  cards sync || fail "the pass should pass"
  assert_equals "Failed" "$(card_of)" "a failed worker with a hold dated ahead reads Failed"
  pass "fm-t3-crew-status: a future hold reads Scheduled, a park reads Parked, and trouble outranks both"
}

# park_until <id> <date> -> a parked hold on the row with a date, written
# around bin/fm-parked-pile.sh, which never dates a park.
park_until() {
  (cd "$HOME_DIR" && tasks-axi hold "$1" --reason "parked for the test" --kind parked --until "$2") >/dev/null \
    || fail "could not park $1 until $2"
}

test_a_park_never_comes_back_by_date() {
  local day
  for day in 2099-01-01 "$(date +%Y-%m-%d)" 2000-01-01; do
    make_home "park-$day"
    park_until w1 "$day"
    cards sync || fail "the pass should pass"
    assert_equals "Parked" "$(card_of)" "a park dated $day reads Parked, never Waiting for captain"
  done
  pass "fm-t3-crew-status: a park reads Parked whatever date was written on it"
}

# A date in this year shows no year.
test_a_date_this_year_shows_no_year() {
  make_home put-off-this-year
  FM_CAPTAIN_HOLD_NOW="$(date +%Y)-01-01T00:00:00Z" captain hold w1 --reason "pick the layout" --until "$(date +%Y)-12-31" >/dev/null \
    || fail "a dated hold should succeed"
  cards sync || fail "the pass should pass"
  case "$(date +%m-%d)" in
    12-31) assert_equals "$WAITING" "$(card_of)" "a call put off to today is live" ;;
    *) assert_equals "Scheduled · 31 Dec" "$(card_of)" "a date in this year shows no year" ;;
  esac
  pass "fm-t3-crew-status: a date in this year shows no year"
}

test_a_call_behind_unfinished_work_is_not_due() {
  make_home behind
  declares 'done [at=1700000000] [switch-ons=none]: report ready'
  mkdir -p "$HOME_DIR/data/w1" && printf 'report\n' > "$HOME_DIR/data/w1/report.md"
  worker_meta w1 scout
  (cd "$HOME_DIR" && tasks-axi add fix "the fix it waits for" --repo sample) >/dev/null || fail "could not add the blocker"
  captain hold w1-call --title "Publish it" --reason "after the fix lands" --origin w1 --repo sample >/dev/null \
    || fail "a captain hold should succeed"
  (cd "$HOME_DIR" && tasks-axi block w1-call --by fix) >/dev/null || fail "could not block the call"
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "a call waiting behind unfinished work is not the captain's move yet"
  (cd "$HOME_DIR" && tasks-axi "done" fix) >/dev/null || fail "could not finish the blocker"
  cards sync || fail "the pass should pass"
  assert_equals "$WAITING" "$(card_of)" "once that work is done the call is due"
  pass "fm-t3-crew-status: a captain call behind unfinished work is due only when that work is done"
}

# future_hold <id> <reason> -> an open future hold with that reason on the row.
future_hold() {
  (cd "$HOME_DIR" && tasks-axi hold "$1" --reason "$2" --kind future) >/dev/null \
    || fail "could not hold $1 for later"
}

test_bedtime_hold_reads_scheduled() {
  local head bedtime='☾︎ Scheduled'
  make_home bedtime
  worker_meta w1 scout
  future_hold w1 "At bedtime: run the supervised move"
  declares 'paused [at=1700000000]: waiting for the go'
  cards sync || fail "the pass should pass"
  assert_equals "$bedtime" "$(card_of)" "a paused worker held for bedtime reads Scheduled"
  turn_is running
  cards sync || fail "the pass should pass"
  assert_equals "" "$(card_of)" "a worker at work shows T3's own Working"
  turn_is settled
  mkdir -p "$HOME_DIR/data/w1" && printf 'report\n' > "$HOME_DIR/data/w1/report.md"
  declares 'done [at=1700000000] [switch-ons=none]: report ready'
  cards sync || fail "the pass should pass"
  assert_equals "$bedtime" "$(card_of)" "a finished worker held for bedtime reads Scheduled"
  declares 'blocked [at=1700000000]: the fixture repository is missing'
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "a blocked worker keeps Queued under a bedtime hold"
  declares 'failed [at=1700000000]: the reproduction does not hold'
  cards sync || fail "the pass should pass"
  assert_equals "Failed" "$(card_of)" "a failed worker keeps its label under a bedtime hold"

  make_home bedtime-other-reason
  worker_meta w1 scout
  future_hold w1 "After the release: run the move"
  declares 'paused [at=1700000000]: waiting for the go'
  cards sync || fail "the pass should pass"
  assert_equals "Scheduled" "$(card_of)" "a future hold with another reason reads Scheduled with no moon"

  make_home bedtime-origin
  worker_meta w1 scout
  captain hold w1-later --title "Later" --reason "At bedtime: start the tests" --origin w1 --repo sample >/dev/null \
    || fail "an origin hold should succeed"
  (cd "$HOME_DIR" && tasks-axi hold w1-later --reason "At bedtime: start the tests" --kind future) >/dev/null \
    || fail "could not make the origin hold future"
  declares 'paused [at=1700000000]: waiting for the go'
  cards sync || fail "the pass should pass"
  assert_equals "$bedtime" "$(card_of)" "a bedtime hold raised for the worker counts through its origin"

  make_home bedtime-captain
  worker_meta w1 scout
  future_hold w1 "At bedtime: run the move"
  captain hold w1-call --title "Call" --reason "pick the layout" --origin w1 --repo sample >/dev/null \
    || fail "a captain hold should succeed"
  declares 'paused [at=1700000000]: waiting for the go'
  cards sync || fail "the pass should pass"
  assert_equals "$WAITING" "$(card_of)" "a live captain hold outranks bedtime"

  make_home bedtime-testing
  in_a_run
  future_hold w1 "At bedtime: run the move"
  run_is running
  cards sync || fail "the pass should pass"
  assert_equals "$TESTING" "$(card_of)" "an active run outranks bedtime"

  make_home bedtime-landing
  git -C "$HOME_DIR/copy" symbolic-ref HEAD refs/heads/main
  git -C "$HOME_DIR/copy" commit -q --allow-empty -m init
  git -C "$HOME_DIR/copy" checkout -q -b fm/w1
  git -C "$HOME_DIR/copy" commit -q --allow-empty -m work
  head=$(git -C "$HOME_DIR/copy" rev-parse HEAD)
  worker_meta w1 ship t3code "project=$HOME_DIR/copy" mode=local-only yolo=off
  future_hold w1 "At bedtime: run the move"
  declares "done [at=1700000000] [switch-ons=none]: ready in branch fm/w1 at $head"
  cards sync || fail "the pass should pass"
  assert_equals "$WAITING" "$(card_of)" "a landing that needs the captain outranks bedtime"
  pass "fm-t3-crew-status: a bedtime hold reads Scheduled for a settled worker and never hides a broken one"
}

# A captain call put off to a date after today reads Scheduled with that date;
# the same hold dated today or earlier, or never dated, is a live captain call.
test_captain_hold_dated_ahead_is_scheduled() {
  local today
  today=$(date +%Y-%m-%d)
  make_home dated-ahead
  captain hold w1 --reason "pick the layout" --until 2099-01-01 >/dev/null || fail "a dated hold should succeed"
  cards sync || fail "the pass should pass"
  assert_equals "Scheduled · 1 Jan 2099" "$(card_of)" "a captain hold whose date has not arrived reads Scheduled with its date"
  declares 'needs-decision [key=layout] [at=1700000000]: which layout'
  cards sync || fail "the pass should pass"
  assert_equals "Scheduled · 1 Jan 2099" "$(card_of)" "a put-off worker's open question stays put off with it"
  make_home dated-today
  FM_CAPTAIN_HOLD_NOW=1999-12-01T00:00:00Z captain hold w1 --reason "pick the layout" --until "$today" >/dev/null \
    || fail "a hold put off to what is now today should succeed"
  cards sync || fail "the pass should pass"
  assert_equals "$WAITING" "$(card_of)" "a captain hold dated today is a live call"
  make_home dated-past
  FM_CAPTAIN_HOLD_NOW=1999-12-01T00:00:00Z captain hold w1 --reason "pick the layout" --until 2000-01-01 >/dev/null \
    || fail "a hold put off to a date now past should succeed"
  cards sync || fail "the pass should pass"
  assert_equals "$WAITING" "$(card_of)" "a captain hold whose date has passed is a live call"
  make_home undated
  captain hold w1 --reason "pick the layout" >/dev/null || fail "an undated hold should succeed"
  cards sync || fail "the pass should pass"
  assert_equals "$WAITING" "$(card_of)" "a captain hold with no date is a live call"
  make_home dated-and-undated
  captain hold w1 --reason "pick the layout" --until 2099-01-01 >/dev/null || fail "a dated hold should succeed"
  captain hold w1-other --title "Other" --reason "pick the colour" --origin w1 --repo sample >/dev/null \
    || fail "an origin hold should succeed"
  hold_kind w1-other parked
  cards sync || fail "the pass should pass"
  assert_equals "Parked" "$(card_of)" "a parked call for the worker outranks one put off to a date"
  finished_unlanded_ship dated-ship
  captain hold w1 --reason "look after the trip" --until 2099-01-01 >/dev/null || fail "a dated hold should succeed"
  cards sync || fail "the pass should pass"
  assert_equals "Scheduled · 1 Jan 2099" "$(card_of)" "a finished ship with a hold dated ahead reads Scheduled"
  finished_unlanded_ship dated-today-ship
  FM_CAPTAIN_HOLD_NOW=1999-12-01T00:00:00Z captain hold w1 --reason "look after the trip" --until "$today" >/dev/null \
    || fail "a hold put off to what is now today should succeed"
  cards sync || fail "the pass should pass"
  assert_equals "$WAITING" "$(card_of)" "a finished ship's approval is the captain's again once the date arrives"
  pass "fm-t3-crew-status: a captain hold not yet due reads Scheduled and a due or undated one waits on the captain"
}

# read_out -> the WAITING FOR CAPTAIN lines of a real drain of this home.
read_out() {
  home_env "$ROOT/bin/fm-wake-drain.sh" 2>/dev/null | sed -n '/^WAITING FOR CAPTAIN/,/^OPEN DECISIONS (/p'
}

# What a card shows in orange is what firstmate is told waits on the captain,
# from one rule: a board, a landing, and a call each appear once, and a park
# takes the board and the landing off both.
test_the_read_out_lists_what_the_cards_show() {
  local out
  finished_scout list-board
  arm_board
  cards sync || fail "the pass should pass"
  assert_equals "$WAITING" "$(card_of)" "the open board is the captain's move on the card"
  out=$(read_out)
  assert_contains "$out" "w1: its review board is open to the captain (lavish-board)" "the read-out lists the same board"
  captain hold w1-call --title "Which layout" --reason "pick one" --origin w1 --repo sample >/dev/null \
    || fail "a captain hold should succeed"
  out=$(read_out)
  assert_contains "$out" "w1-call (for w1): Which layout" "the call is listed"
  assert_not_contains "$out" "its review board is open" "a board is not listed beside a call already listed for its task"
  answer w1-call || fail "the answer should succeed"
  hold_kind w1 parked
  cards sync || fail "the pass should pass"
  assert_equals "Parked" "$(card_of)" "the captain's park takes the board off the card"
  out=$(read_out)
  assert_not_contains "$out" "its review board is open" "and off the read-out"

  finished_scout list-board-future
  arm_board
  future_hold w1 "After the release: run the move"
  cards sync || fail "the pass should pass"
  assert_equals "Scheduled" "$(card_of)" "a future hold takes the board off the card"
  out=$(read_out)
  assert_not_contains "$out" "its review board is open" "and off the read-out"

  finished_scout list-board-failed
  arm_board
  declares 'failed [at=1700000000]: the reproduction does not hold'
  cards sync || fail "the pass should pass"
  assert_equals "Failed" "$(card_of)" "a failed worker's board is not the captain's move on the card"
  out=$(read_out)
  assert_not_contains "$out" "its review board is open" "nor on the read-out"

  finished_unlanded_ship list-landing
  cards sync || fail "the pass should pass"
  assert_equals "$WAITING" "$(card_of)" "the landing needs the captain's word on the card"
  out=$(read_out)
  assert_contains "$out" "w1: finished, and landing it needs the captain's word" "the read-out lists the same landing"
  worker_meta w1 ship t3code "project=$HOME_DIR/copy" mode=local-only yolo=on
  cards sync || fail "the pass should pass"
  assert_equals "Queued" "$(card_of)" "with yolo on the landing is firstmate's"
  out=$(read_out)
  assert_not_contains "$out" "landing it needs" "and the read-out no longer lists it"
  pass "fm-wake-drain.sh: the read-out lists the boards, landings, and calls the cards show as the captain's move"
}

# A park follows what the captain parked: parking a call a worker raised sets
# that call aside, not the worker's own landing or board, which still wait on
# him on the card and in the read-out, while the parked call is never named.
test_a_parked_call_leaves_its_workers_landing_and_board() {
  local out
  finished_unlanded_ship parked-call-landing
  captain hold w1-call --title "Which pen" --reason "pick a pen" --origin w1 --repo sample >/dev/null \
    || fail "a captain hold should succeed"
  home_env "$ROOT/bin/fm-parked-pile.sh" park w1-call --words "not now" >/dev/null || fail "parking the call failed"
  cards sync || fail "the pass should pass"
  assert_equals "$WAITING" "$(card_of)" "a parked call hid its worker's landing on the card"
  out=$(read_out)
  assert_contains "$out" "w1: finished, and landing it needs the captain's word" "a parked call hid its worker's landing from the read-out"
  assert_not_contains "$out" "w1-call" "the read-out named the parked call"

  finished_scout parked-call-board
  arm_board
  captain hold w1-call --title "Which pen" --reason "pick a pen" --origin w1 --repo sample >/dev/null \
    || fail "a captain hold should succeed"
  home_env "$ROOT/bin/fm-parked-pile.sh" park w1-call --words "not now" >/dev/null || fail "parking the call failed"
  cards sync || fail "the pass should pass"
  assert_equals "$WAITING" "$(card_of)" "a parked call hid its worker's open board on the card"
  out=$(read_out)
  assert_contains "$out" "w1: its review board is open to the captain (lavish-board)" "a parked call hid its worker's board from the read-out"
  pass "fm-t3-crew-status: a parked call sets aside only itself, never its worker's landing or board"
}

# The waiting list states its totals, lists the landings and the boards first,
# and never leaves a call out: past its byte budget a call is named without its
# title. Session start's compact form carries the same totals and every name.
test_the_read_out_states_totals_and_names_every_call() {
  local out i first_call landing_at board_at
  finished_unlanded_ship totals-cut-only-calls
  second_worker w2 "mcp:aaaaaaaa-0000-4000-8000-000000000002" scout
  printf 'done [at=1700000000]: report ready on the board\n' > "$HOME_DIR/state/w2.status"
  arm_board w2
  for i in $(seq -w 1 32); do
    captain hold "call-$i" --title "Call $i asks the captain to choose between two long alternatives described at length here" \
      --reason "pick one" --repo sample >/dev/null || fail "holding call-$i failed"
  done
  out=$(read_out)
  assert_contains "$out" "WAITING FOR CAPTAIN: 32 calls, 1 board, 1 landing; every one is listed: landings and boards first" \
    "the read-out states its totals"
  assert_contains "$out" "w1: finished, and landing it needs the captain's word" "the landing is listed"
  assert_contains "$out" "w2: its review board is open to the captain (lavish-board)" "the board is listed"
  assert_contains "$out" "more, named without titles to keep this list short (bin/fm-tasks-axi.sh list shows the titles): " \
    "the calls past the budget are named"
  for i in $(seq -w 1 32); do
    assert_contains "$out" "call-$i" "the read-out names call-$i"
  done
  landing_at=$(printf '%s\n' "$out" | grep -n "^w1: finished" | cut -d: -f1)
  board_at=$(printf '%s\n' "$out" | grep -n "^w2: its review board" | cut -d: -f1)
  first_call=$(printf '%s\n' "$out" | grep -n "^call-" | head -n 1 | cut -d: -f1)
  [ -n "$first_call" ] && [ "$landing_at" -lt "$first_call" ] && [ "$board_at" -lt "$first_call" ] \
    || fail "the landing and the board must come before the calls: $out"
  out=$(home_env "$ROOT/bin/fm-wake-drain.sh" --preview "$HOME_DIR/preview.summary" --compact 2>/dev/null)
  assert_contains "$out" "WAITING FOR CAPTAIN: 32 calls, 1 board, 1 landing (names only; titles in bin/fm-wake-drain.sh" \
    "the compact form states the same totals"
  assert_contains "$out" "  landings: w1" "the compact form names the landing"
  assert_contains "$out" "  boards: w2 (lavish-board)" "the compact form names the board"
  assert_contains "$out" "  calls, newest first: call-32, call-31" "the compact form names the calls, newest first"
  assert_contains "$out" "call-02, call-01" "the compact form names every call"
  assert_not_contains "$out" "Call 01 asks" "the compact form leaves the titles to the drain"
  pass "fm-wake-drain.sh: the waiting list states its totals and names every landing, board and call"
}

test_unreadable_status_log_leaves_the_card() {
  finished_scout unreadable-log
  arm_board
  cards sync || fail "the pass should pass"
  assert_equals "$WAITING" "$(card_of)" "the review board shows first"
  FM_T3_ID=$THREAD t3_fake_set 'w.threads[process.env.FM_T3_ID].statusLabel = "Unchanged"'
  chmod 000 "$HOME_DIR/state/w1.status"
  cards sync
  chmod 644 "$HOME_DIR/state/w1.status"
  assert_equals "Unchanged" "$(card_of)" "a status log that cannot be read changes no card"
  pass "fm-t3-crew-status: a status log that cannot be read leaves the card alone"
}

# A turn T3 reports in no known way leaves a card whose label depends on the
# turn as it is: T3's failed status is neither working nor between turns.
test_unreadable_turn_leaves_the_card() {
  local out
  make_home unread-turn
  turn_is failed
  FM_T3_ID=$THREAD t3_fake_set 'w.threads[process.env.FM_T3_ID].statusLabel = "Unchanged"'
  jq -n --arg t "$THREAD" '{cards: [{thread: $t, between: "Waiting", waiting: "Waiting", working: ""}]}' > "$HOME_DIR/cards.json"
  # shellcheck disable=SC2016 # Positional parameters expand in the child shell.
  out=$(home_env bash -c '. "$1/bin/fm-backend.sh" && fm_backend_source t3code && fm_backend_t3code_mcp crew-status --file "$2"' \
    _ "$ROOT" "$HOME_DIR/cards.json") || fail "the pass should succeed: $out"
  assert_equals '"left"' "$(printf '%s' "$out" | jq '.cards[0].outcome')" "the card is left"
  assert_equals "Unchanged" "$(card_of)" "a turn that cannot be read changes no card"
  jq -n --arg t "$THREAD" --arg w "$WAITING" '{cards: [{thread: $t, between: $w, waiting: $w, working: $w}]}' > "$HOME_DIR/cards.json"
  # shellcheck disable=SC2016 # Positional parameters expand in the child shell.
  home_env bash -c '. "$1/bin/fm-backend.sh" && fm_backend_source t3code && fm_backend_t3code_mcp crew-status --file "$2"' \
    _ "$ROOT" "$HOME_DIR/cards.json" >/dev/null || fail "the second pass should succeed"
  assert_equals "$WAITING" "$(card_of)" "a label that does not depend on the turn is still set"
  pass "fm-t3-crew-status: a turn T3 cannot report leaves a card whose label depends on it"
}

test_older_t3_breaks_nothing() {
  local out rc
  teardown_home older
  t3_fake_set 'delete w.statusLabels'
  captain hold w1 --reason "pick the layout" >"$HOME_DIR/out" 2>&1 || fail "an older T3 must not fail the hold"
  assert_equals 0 "$(grep -c "could not" "$HOME_DIR/out")" "an older T3 is no failure to report"
  assert_equals 0 "$(updates)" "an older T3 is sent nothing it would refuse"
  cards sync || fail "an older T3 is no failed pass"

  t3_fake_set 'w.statusLabels = true'
  cards sync || fail "the pass should pass"
  assert_equals "$WAITING" "$(card_of)" "the card catches up once T3 has the label"
  cards clear w1 || fail "clear should pass"

  t3_fake_set 'delete w.statusLabels'
  captain hold w1 --reason "pick the layout, still" >/dev/null || fail "a repeat hold should succeed"
  out=$(home_env FM_ROOT_OVERRIDE="$ROOT" "$ROOT/bin/fm-teardown.sh" w1 2>&1)
  rc=$?
  expect_code 0 "$rc" "an older T3 must not fail cleanup: $out"
  pass "fm-t3-crew-status: an older T3 breaks no hold or cleanup, and the card catches up after an update"
}

start_watcher() {
  fm_test_track_watcher_state "$HOME_DIR/state"
  FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$HOME_DIR/state" FM_CONFIG_OVERRIDE="$HOME_DIR/config" \
    FM_DATA_OVERRIDE="$HOME_DIR/data" PATH="$HOME_DIR/fakebin:$PATH" FM_POLL=1 FM_SIGNAL_GRACE=1 \
    FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=999999 "$ROOT/bin/fm-watch.sh" >/dev/null 2>&1 &
}

await_card_then_stop_watcher() {  # <label>
  local i=0
  while [ "$i" -lt 150 ] && [ "$(card_of)" != "$1" ]; do
    sleep 0.1
    i=$((i + 1))
  done
  FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$HOME_DIR/state" "$ROOT/bin/fm-watch-arm.sh" --stop >/dev/null 2>&1 || true
}

test_watcher_repairs_within_its_loop() {
  make_home watcher
  t3_fake_set 'w.failTools = { t3_thread_update: { code: "orchestration_error", message: "no" } }'
  captain hold w1 --reason "pick the layout" >/dev/null 2>&1 || fail "hold should succeed"
  t3_fake_set 'delete w.failTools'
  start_watcher
  await_card_then_stop_watcher "$WAITING"
  assert_equals "$WAITING" "$(card_of)" "the watcher applies the label a failed update missed"
  assert_present "$HOME_DIR/state/.t3-present-sync" "the watcher paces its repairs"
  pass "fm-watch.sh: repairs a missed label within its loop"
}

test_watcher_shows_an_active_run() {
  make_home watcher-run
  in_a_run
  run_is running
  start_watcher
  await_card_then_stop_watcher "$TESTING"
  assert_equals "$TESTING" "$(card_of)" "the watcher shows Testing with no event to start from"
  pass "fm-watch.sh: its pass finds an active run on a worker no event named"
}

test_watcher_brings_the_wait_back_when_the_run_ends() {
  local i=0
  make_home watcher-turn
  captain hold w1 --reason "pick the layout" >/dev/null || fail "hold should succeed"
  turn_is running
  start_watcher
  await_card ""
  while [ "$i" -lt 100 ] && ! t3_fake_calls t3_thread_wait | grep -q run-1; do
    sleep 0.1
    i=$((i + 1))
  done
  assert_equals "" "$(card_of)" "the watcher's pass drops the wait while the worker is mid-turn"
  t3_fake_calls t3_thread_wait | grep -q run-1 || fail "the watcher's T3 wait never watched the run"
  turn_is settled
  await_card_then_stop_watcher "$WAITING"
  assert_equals "$WAITING" "$(card_of)" "the run's end brings the wait back long before the minute pass"
  pass "fm-watch.sh: a T3 run ending with the hold open brings the wait back at once"
}

test_wait_shows_only_between_turns
test_inbox_delivery_drops_the_wait_at_once
test_concurrent_syncs_end_on_the_latest_read
test_watcher_brings_the_wait_back_when_the_run_ends
test_hold_labels_and_release_clears
test_answer_and_repeat_hold_are_clean
test_status_decision_alone_is_no_captain_wait
test_origin_holds_label_until_the_last_ends
test_failed_label_converges_on_the_next_sync
test_server_down_converges_after_restart
test_restart_that_loses_labels_is_republished
test_live_label_is_the_base
test_unreadable_backlog_leaves_the_card
test_gone_thread_or_worker_is_no_failure
test_only_t3_workers_are_labelled
test_clear_takes_the_label_off_while_the_hold_stays
test_teardown_clears_before_it_archives
test_testing_follows_the_run
test_a_pass_that_finds_another_running_is_owed
test_waiting_outranks_testing
test_a_scout_never_shows_testing
test_declared_states_label_between_turns
test_waiting_is_a_wait_that_ends_by_itself
test_trouble_outranks_a_running_job
test_a_job_wait_pause_reads_waiting
test_a_waiting_thread_reads_waiting
test_a_waiting_thread_keeps_the_captains_move
test_a_waiting_thread_follows_crew_states_reading
test_a_repeat_pass_reads_a_waiting_thread_afresh
test_decision_key_alone_is_firstmates_move
test_finished_ship_follows_its_merge_posture
test_merged_pr_no_longer_waits_for_the_captain
test_merged_direct_pr_no_longer_waits_for_the_captain
test_future_and_parked_holds
test_a_park_never_comes_back_by_date
test_a_date_this_year_shows_no_year
test_a_call_behind_unfinished_work_is_not_due
test_bedtime_hold_reads_scheduled
test_open_board_is_the_captains_move
test_open_board_precedence
test_captain_hold_dated_ahead_is_scheduled
test_the_read_out_lists_what_the_cards_show
test_a_parked_call_leaves_its_workers_landing_and_board
test_the_read_out_states_totals_and_names_every_call
test_unreadable_status_log_leaves_the_card
test_unreadable_turn_leaves_the_card
test_older_t3_breaks_nothing
test_watcher_repairs_within_its_loop
test_watcher_shows_an_active_run

echo "ok: fm-t3-crew-status"
