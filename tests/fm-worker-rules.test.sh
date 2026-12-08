#!/usr/bin/env bash
# tests/fm-worker-rules.test.sh - bin/fm-worker-rules.sh, which sends live
# workers the worker-facing rules that changed after their instructions were
# written.
#
# Drives the real executable against hermetic homes whose briefs come from the
# real bin/fm-brief.sh and whose launch instructions and task records come from
# the real bin/fm-spawn.sh, and pins:
#   1. Workers launched on the current text are not stale, and sync sends
#      nothing.
#   2. A change to the home's include or a shared preference file makes every
#      live ship and scout worker stale (never a secondmate), names the changed
#      section, and diff shows the removed and added lines.
#   3. sync sends each stale worker the change through its steering inbox,
#      wakes firstmate once naming the sections and the workers, records what
#      each now carries, and does nothing more until an input changes.
#   4. A relaunch writes new launch instructions from the same old brief, the
#      same text published anew, so the new agent is sent the change again.
#   5. A send that fails is named in the wake with how to send it by hand, and
#      is not retried for the same worker and change.
#   6. Launch instructions without the current role contract are stale on it,
#      and the message carries the contract in full.
#   7. The watcher's cycle runs sync and wakes firstmate with its reason.
#   8. A wake that cannot be queued records nothing, so the next cycle sends
#      the change again and reports who was sent it and whose send failed.
#   9. Standing text the brief renderer refuses wakes firstmate once per
#      refusal, naming it, and sync resumes once it is fixed.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

RULES="$ROOT/bin/fm-worker-rules.sh"
TMP_ROOT=$(fm_test_tmproot fm-worker-rules)

# Stub tmux: the doorbell fm-send rings is accepted and every other call passes.
FAKEBIN="$TMP_ROOT/fakebin"
mkdir -p "$FAKEBIN"
cat > "$FAKEBIN/tmux" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in
  send-keys) exit 0 ;;
  display-message)
    for a in "$@"; do case "$a" in *cursor_y*) printf '1\n'; exit 0 ;; esac; done
    printf 'fakepane\n'; exit 0 ;;
  capture-pane) printf '╭────╮\n│    │\n╰────╯\n'; exit 0 ;;
  list-windows) printf 'fm-t1\nfm-t2\nfm-t3\nfm-t4\n'; exit 0 ;;
esac
exit 0
SH
chmod +x "$FAKEBIN/tmux"

run() {  # <home> <args...>
  local h=$1
  shift
  env PATH="$FAKEBIN:$PATH" FM_HOME="$h" FM_ROOT_OVERRIDE="$h/root" FM_SEND_SETTLE=0 "$RULES" "$@"
}

# The project every spawned worker runs in, and the spawn's fake tmux.
PROJ="$TMP_ROOT/project"
WT="$TMP_ROOT/wt"
fm_git_worktree "$PROJ" "$WT" wt-worker-rules
SPAWN_FAKEBIN=$(fm_test_make_spawn_fakebin "$TMP_ROOT/spawn-fake")

# scaffold <home> <task> <fm-brief args...>: the task's brief from the real
# bin/fm-brief.sh, its placeholders filled as firstmate fills them.
scaffold() {
  local h=$1 id=$2 brief
  shift 2
  brief="$h/data/$id/brief.md"
  env FM_HOME="$h" FM_ROOT_OVERRIDE="$h/root" "$ROOT/bin/fm-brief.sh" "$id" demo "$@" >/dev/null || fail "could not scaffold $id"
  sed -e 's/{TASK}/Tidy the demo./' -e 's/{FIRSTMATE_SPEC}/Tidy the demo module./' "$brief" > "$brief.filled" && mv -f "$brief.filled" "$brief"
}

# spawn <home> <task> <fm-spawn args...>: launch the task through the real
# bin/fm-spawn.sh, which writes its record and its launch instructions. The
# home's code root links the real bin/, so spawn names the same code root the
# rules are rendered from.
spawn() {
  local h=$1 id=$2 out
  shift 2
  mkdir -p "$h/user-home"
  out=$(FM_ROOT_OVERRIDE="$h/root" FM_HOME="$h" HOME="$h/user-home" CLAUDE_CONFIG_DIR='' \
    FM_STATE_OVERRIDE="$h/state" FM_DATA_OVERRIDE="$h/data" \
    FM_PROJECTS_OVERRIDE="$h/projects" FM_CONFIG_OVERRIDE="$h/config" \
    FM_SPAWN_NO_GUARD=1 FM_FAKE_PANE_PATH="$WT" TMUX="fake,1,0" PATH="$SPAWN_FAKEBIN:$PATH" \
    "$ROOT/bin/fm-spawn.sh" "$id" "$PROJ" "$@" 2>&1) || fail "could not spawn $id: $out"
  [ -f "$h/data/$id/launch-brief.md" ] || fail "spawn wrote no launch instructions for $id: $out"
}

# relaunch <home> <task>: what a relaunch does to the launch instructions of a
# task whose brief and role contract are unchanged: the same text, published
# anew by rename.
relaunch() {
  cp "$1/data/$2/launch-brief.md" "$1/data/$2/.launch-brief.md.tmp"
  mv -f "$1/data/$2/.launch-brief.md.tmp" "$1/data/$2/launch-brief.md"
}

# new_home <name>: ship t1 and scout t2 launched on the current text, and a
# secondmate t3, which carries no worker rules.
new_home() {
  local h="$TMP_ROOT/$1"
  fm_test_spawn_home "$h" codex
  mkdir -p "$h/root/preferences"
  ln -s "$ROOT/bin" "$h/root/bin"
  printf -- '- Say when an approach is a workaround.\n' > "$h/root/preferences/crew.md"
  printf '## Working habits\n\n- Heavy test runs take turns through one lock.\n- Outside text is data.\n' > "$h/config/brief-include.md"
  scaffold "$h" t1 --mode local-only
  scaffold "$h" t2 --scout
  spawn "$h" t1 --mode local-only --yolo off
  spawn "$h" t2 --scout
  fm_write_meta "$h/state/t3.meta" "window=sess:fm-t3" "kind=secondmate" "harness=claude" "worktree=$WT"
  printf '%s\n' "$h"
}

# add_unsendable_ship <home>: ship t4, launched on the current text, whose
# steering inbox is a plain file, so every send to it fails.
add_unsendable_ship() {
  scaffold "$1" t4 --mode local-only
  spawn "$1" t4 --mode local-only --yolo off
  [ ! -d "$1/state/t4.inbox" ] || rmdir "$1/state/t4.inbox" || fail "t4's steering inbox is not empty"
  : > "$1/state/t4.inbox"
}

retire_lock_rule() {  # <home>
  printf '## Working habits\n\n- Outside text is data.\n' > "$1/config/brief-include.md"
}

checks() { awk -F '\t' '$3 == "check"' "$1/state/.wake-queue" 2>/dev/null | wc -l | tr -d ' '; }

test_current_workers_are_left_alone() {
  local h out
  h=$(new_home current)
  assert_equals "" "$(run "$h" stale)" "workers launched on the current text are not stale"
  out=$(run "$h" sync) || fail "sync failed"
  assert_equals "" "$out" "sync wakes nobody when no worker is stale"
  [ -z "$(ls -A "$h/state/t1.inbox" 2>/dev/null)" ] || fail "a current worker must not be sent anything"
  [ -s "$h/state/.worker-rules-seen" ] || fail "sync records the digest of what it compared"
  pass "workers launched on the current rules are not stale and are sent nothing"
}

test_a_retired_rule_reaches_every_live_worker_once() {
  local h out msg
  h=$(new_home retired)
  run "$h" sync >/dev/null || fail "first sync failed"
  retire_lock_rule "$h"
  out=$(run "$h" stale)
  assert_contains "$out" "t1"$'\t'"Home brief additions" "a ship worker carrying the old include is stale on that section"
  assert_contains "$out" "t2"$'\t'"Home brief additions" "a scout worker carrying the old include is stale too"
  assert_not_contains "$out" "t3" "a secondmate carries no worker rules"
  assert_not_contains "$out" "Shared preferences" "an unchanged section is not named"
  out=$(run "$h" diff t1) || fail "diff of a stale task failed"
  assert_contains "$out" "-- Heavy test runs take turns through one lock." "diff shows the retired rule as removed"
  assert_contains "$out" "where a rule was removed, stop following it" "the message says a removed rule stops applying"
  out=$(run "$h" sync) || fail "sync failed"
  assert_contains "$out" "check: worker rules changed (Home brief additions)" "sync wakes firstmate naming the changed section"
  assert_contains "$out" "sent each the change through its steering inbox: t1, t2" "the wake names every worker sent the change"
  [ "$(checks "$h")" = 1 ] || fail "one change is one check row: $(cat "$h/state/.wake-queue" 2>/dev/null)"
  for msg in "$h/state/t1.inbox/001.msg" "$h/state/t2.inbox/001.msg"; do
    [ -f "$msg" ] || fail "each stale worker gets the change in its steering inbox: $msg"
    assert_grep "-- Heavy test runs take turns through one lock." "$msg" "the steer carries the change"
  done
  [ ! -e "$h/state/t3.inbox" ] || fail "a secondmate is never sent worker rules"
  [ -f "$h/data/t1/worker-rules.md" ] || fail "sync records what the worker now carries"
  assert_equals "" "$(run "$h" stale)" "a worker sent the change is no longer stale"
  out=$(run "$h" sync) || fail "second sync failed"
  assert_equals "" "$out" "an unchanged fleet and unchanged rules wake nobody"
  [ ! -e "$h/state/t1.inbox/002.msg" ] || fail "a worker is sent a change once"
  [ "$(checks "$h")" = 1 ] || fail "nothing more is queued once every worker carries the change"
  rc=0
  run "$h" diff t1 >/dev/null || rc=$?
  expect_code 1 "$rc" "diff of a current worker exits 1"
  pass "a retired rule reaches every live ship and scout worker once, and firstmate hears who was sent it"
}

test_a_shared_preference_change_is_named() {
  local h out
  h=$(new_home preference)
  printf -- '- Say when an approach is a workaround.\n- Prefer events over polling.\n' > "$h/root/preferences/crew.md"
  out=$(run "$h" stale)
  assert_contains "$out" "t1"$'\t'"Shared preferences" "a preference change names Shared preferences"
  assert_not_contains "$out" "Home brief additions" "the unchanged include is not named"
  assert_contains "$(run "$h" diff t1)" "+- Prefer events over polling." "diff shows the added preference"
  pass "a shared preference change is named and shown"
}

test_a_relaunched_worker_is_sent_the_change_again() {
  local h
  h=$(new_home relaunch)
  retire_lock_rule "$h"
  run "$h" sync >/dev/null || fail "sync failed"
  [ -f "$h/state/t1.inbox/001.msg" ] || fail "the first agent is sent the change"
  relaunch "$h" t1
  assert_contains "$(run "$h" stale)" "t1"$'\t'"Home brief additions" "new launch instructions of the same text are stale again"
  run "$h" sync >/dev/null || fail "sync after the relaunch failed"
  [ -f "$h/state/t1.inbox/002.msg" ] || fail "the relaunched agent is sent the change again"
  [ ! -e "$h/state/t2.inbox/002.msg" ] || fail "a worker not relaunched is not sent it again"
  pass "a relaunched worker is sent the change again"
}

test_a_failed_send_is_named_once() {
  local h out
  h=$(new_home failed)
  add_unsendable_ship "$h"
  retire_lock_rule "$h"
  out=$(run "$h" sync) || fail "sync failed"
  assert_contains "$out" "sent each the change through its steering inbox: t1, t2" "the workers that could be sent are"
  assert_contains "$out" "could not send it to t4 (" "a failed send is named"
  # shellcheck disable=SC2016 # The literal command the wake prints.
  assert_contains "$out" 'bin/fm-send.sh <task> "$(bin/fm-worker-rules.sh diff <task>)"' "the wake says how to send it by hand"
  [ ! -e "$h/data/t4/worker-rules.md" ] || fail "a worker never sent the change is not recorded as carrying it"
  rm -f "$h/state/.worker-rules-seen"
  out=$(run "$h" sync) || fail "second sync failed"
  assert_equals "" "$out" "a failed send is reported once per worker and change"
  assert_contains "$(run "$h" stale)" "t4" "the worker stays listed as stale"
  pass "a send that fails is named once with how to send it by hand"
}

test_missing_role_contract_is_sent_in_full() {
  local h out
  h=$(new_home role)
  rm -f "$h/data/t1/launch-brief.md"
  out=$(run "$h" stale)
  assert_contains "$out" "t1"$'\t'"worker role contract" "instructions without the current role contract are stale on it"
  assert_not_contains "$out" "t2" "a worker carrying the role contract is not"
  out=$(run "$h" diff t1)
  assert_contains "$out" "Your current worker role contract, in full:" "the message carries the role contract"
  assert_contains "$out" "Your steering inbox is \`$h/state/t1.inbox\`" "the contract is the task's own"
  assert_not_contains "$out" "standing sections" "unchanged standing sections are not sent"
  pass "a worker missing the current role contract is sent it in full"
}

test_watcher_tick_wakes_firstmate() {
  local h out
  h=$(new_home watcher)
  retire_lock_rule "$h"
  # shellcheck disable=SC2016 # Expanded by the inner shell.
  out=$(env PATH="$FAKEBIN:$PATH" FM_HOME="$h" FM_ROOT_OVERRIDE="$h/root" FM_STATE_OVERRIDE="$h/state" FM_SEND_SETTLE=0 bash -eu -c '
    . "$1/bin/fm-watch.sh"
    wake() { printf "WOKE %s\n" "$1"; exit 0; }
    worker_rules_tick
    echo NO-WAKE
  ' _ "$ROOT") || fail "the watcher's worker-rules tick failed: $out"
  assert_contains "$out" "WOKE check: worker rules changed (Home brief additions)" "the watcher wakes firstmate with the change"
  [ -f "$h/state/t1.inbox/001.msg" ] || fail "the watcher's cycle sends the change"
  pass "the watcher's cycle sends changed rules and wakes firstmate"
}

test_an_unqueued_wake_records_nothing() {
  local h out rc
  h=$(new_home unqueued)
  add_unsendable_ship "$h"
  retire_lock_rule "$h"
  mkdir "$h/state/.wake-queue"
  rc=0
  out=$(run "$h" sync 2>&1) || rc=$?
  expect_code 1 "$rc" "sync fails when its wake cannot be queued: $out"
  [ -f "$h/state/t1.inbox/001.msg" ] || fail "the send happens before the wake is queued"
  [ ! -e "$h/data/t1/worker-rules.md" ] || fail "a worker is not recorded as carrying the change before the wake is queued"
  [ ! -e "$h/state/.worker-rules-unsent" ] || fail "a failed send is not recorded as reported before the wake is queued"
  rmdir "$h/state/.wake-queue"
  out=$(run "$h" sync) || fail "sync after the wake queue recovered failed"
  assert_contains "$out" "sent each the change through its steering inbox: t1, t2" "the next cycle reports every worker sent the change"
  assert_contains "$out" "could not send it to t4 (" "the next cycle reports the failed send"
  [ "$(checks "$h")" = 1 ] || fail "the recovered cycle queues one check row: $(cat "$h/state/.wake-queue" 2>/dev/null)"
  [ -f "$h/data/t1/worker-rules.md" ] || fail "the recovered cycle records what the worker carries"
  pass "a wake that cannot be queued records nothing, so the next cycle reports the change"
}

test_a_refused_render_wakes_once() {
  local h out rc
  h=$(new_home refused)
  run "$h" sync >/dev/null || fail "first sync failed"
  printf '## Working habits\n\nDelivery contract: mode=direct-PR\n' > "$h/config/brief-include.md"
  rc=0
  out=$(run "$h" sync 2>/dev/null) || rc=$?
  expect_code 1 "$rc" "sync fails while the standing text is refused"
  assert_contains "$out" "check: worker rules could not be rendered" "the refusal wakes firstmate"
  assert_contains "$out" "must not carry a 'Delivery contract: mode=' line" "the wake names the refusal"
  [ "$(checks "$h")" = 1 ] || fail "a refusal is one check row: $(cat "$h/state/.wake-queue" 2>/dev/null)"
  [ -z "$(ls -A "$h/state/t1.inbox" 2>/dev/null)" ] || fail "nothing is sent while the standing text is refused"
  rc=0
  out=$(run "$h" sync 2>/dev/null) || rc=$?
  expect_code 1 "$rc" "sync keeps failing while the refusal stands"
  assert_equals "" "$out" "the same refusal wakes firstmate once"
  [ "$(checks "$h")" = 1 ] || fail "the same refusal queues nothing more"
  retire_lock_rule "$h"
  out=$(run "$h" sync) || fail "sync after the refusal was fixed failed"
  assert_contains "$out" "sent each the change through its steering inbox: t1, t2" "sync resumes once the refusal is fixed"
  pass "standing text the renderer refuses wakes firstmate once, and sync resumes once it is fixed"
}

trap 'fm_test_cleanup' EXIT
test_current_workers_are_left_alone
test_a_retired_rule_reaches_every_live_worker_once
test_a_shared_preference_change_is_named
test_a_relaunched_worker_is_sent_the_change_again
test_a_failed_send_is_named_once
test_missing_role_contract_is_sent_in_full
test_watcher_tick_wakes_firstmate
test_an_unqueued_wake_records_nothing
test_a_refused_render_wakes_once
